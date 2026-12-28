import AppKit
import SkybreakPage

/// Keeps a drawing on its window. The way to find the window and to look again is Freefall's `DrawOverlay` (MIT).
@MainActor final class DrawingFollow {
    private var task: Task<Void, Never>?

    /// `point` is on the drawing, counted from the upper left corner of the main screen.
    func start(at point: CGPoint, moved: @escaping @MainActor (_ right: Double, _ down: Double) -> Void, gone: @escaping @MainActor () -> Void) {
        stop()
        task = Task {
            guard let window = await Task.detached(operation: { ScreenWindow.at(point) }).value else { return }
            var follow = WindowFollow(x: window.corner.x, y: window.corner.y), moves = false
            while !Task.isCancelled {
                // Close behind while it is being moved, and hardly any work while it isn't.
                do { try await Task.sleep(for: .milliseconds(moves ? 16 : 120)) } catch { return }
                let corner = await Task.detached(operation: { ScreenWindow.corner(of: window.id) }).value
                guard !Task.isCancelled else { return }
                switch follow.saw(corner.map { (x: $0.x, y: $0.y) }) {
                case .none: moves = false
                case .moved(let right, let down):
                    moves = true
                    moved(right, down)
                case .gone:
                    gone()
                    return
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

/// A window of another app, as macOS lists it. Asked away from the main thread, because the list can be slow.
private struct ScreenWindow: Sendable {
    struct Corner: Sendable { let x: Double, y: Double }
    let id: CGWindowID
    let corner: Corner

    /// The front one at this place.
    static func at(_ point: CGPoint) -> ScreenWindow? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let own = Int(ProcessInfo.processInfo.processIdentifier)
        for entry in list {
            guard entry[kCGWindowLayer as String] as? Int == 0, entry[kCGWindowOwnerPID as String] as? Int != own,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = entry[kCGWindowNumber as String] as? Int, let frame = bounds(entry), frame.contains(point) else { continue }
            return ScreenWindow(id: CGWindowID(id), corner: Corner(x: frame.minX, y: frame.minY))
        }
        return nil
    }

    static func corner(of id: CGWindowID) -> Corner? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let entry = list.first(where: { $0[kCGWindowNumber as String] as? Int == Int(id) }),
              entry[kCGWindowIsOnscreen as String] as? Bool == true, let frame = bounds(entry) else { return nil }
        return Corner(x: frame.minX, y: frame.minY)
    }

    private static func bounds(_ entry: [String: Any]) -> CGRect? {
        (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
    }
}
