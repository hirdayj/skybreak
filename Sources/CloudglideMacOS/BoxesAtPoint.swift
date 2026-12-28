import AppKit
import ApplicationServices
import CloudglideCore

/// The boxes of what is under a point, from the smallest thing out, for the spotlight. In points from the top left of the main screen.
public enum BoxesAtPoint {
    /// It is only there to make the light fit better, so it gets very little time.
    static let oneMs = 20.0, allMs = 40.0

    public static func read(_ point: Point2D, front: pid_t) -> [Rect2D] {
        guard front > 0, AXIsProcessTrusted() else { return [] }
        let end = MonotonicClock.nowMs() + allMs
        var found: AXUIElement?
        let app = AppThing(AXUIElementCreateApplication(front)).limit(oneMs)
        guard AXUIElementCopyElementAtPosition(app.element, Float(point.x), Float(point.y), &found) == .success, let found else { return [] }
        var boxes: [Rect2D] = [], next: AppThing? = AppThing(found).limit(oneMs)
        while let thing = next, boxes.count < 4, MonotonicClock.nowMs() < end {
            if let place = thing.place { boxes.append(Rect2D(x: place.minX, y: place.minY, width: place.width, height: place.height)) }
            next = MonotonicClock.nowMs() < end ? thing.parent?.limit(oneMs) : nil
        }
        return boxes
    }
}
