/// A drawing belongs to the window it was made on. This tells how far it has to go with it.
public struct WindowFollow: Sendable {
    public enum Change: Equatable, Sendable {
        case none
        case moved(right: Double, down: Double)
        /// Closed, minimized or on another desktop.
        case gone
    }

    private var x: Double, y: Double
    private var misses = 0
    /// Between two desktops a window is missing for a moment.
    static let mostMisses = 2

    public init(x: Double, y: Double) { (self.x, self.y) = (x, y) }

    /// Where its upper left corner is now, or nil when it isn't on the screen.
    public mutating func saw(_ place: (x: Double, y: Double)?) -> Change {
        guard let place else {
            misses += 1
            return misses >= Self.mostMisses ? .gone : .none
        }
        misses = 0
        let right = place.x - x, down = place.y - y
        guard abs(right) > 0.5 || abs(down) > 0.5 else { return .none }
        (x, y) = place
        return .moved(right: right, down: down)
    }
}
