/// Where the spotlight goes. The model points at a picture, so its box is a little off. The app itself knows where the button is.
public enum SpotlightBox {
    /// The real thing the guess means, or nil when none is close enough. `sure`: the model gave a box, and not only a point.
    public static func pick(real: [Rect2D], guess: Rect2D, sure: Bool) -> Rect2D? {
        let fine = real.filter { $0.width >= 6 && $0.height >= 6 }
        guard sure else {
            // The smallest thing under the point that still looks like one thing and not like a part of the window.
            return fine.filter { $0.width <= 480 && $0.height <= 160 }.min { area($0) < area($1) }
        }
        let best = fine.max { overlap($0, guess) < overlap($1, guess) }
        return best.flatMap { overlap($0, guess) >= 0.3 ? $0 : nil }
    }

    private static func area(_ box: Rect2D) -> Double { max(0, box.width) * max(0, box.height) }

    /// 1 is the same box, 0 is nothing in common.
    private static func overlap(_ a: Rect2D, _ b: Rect2D) -> Double {
        let both = max(0, min(a.maxX, b.maxX) - max(a.minX, b.minX)) * max(0, min(a.maxY, b.maxY) - max(a.minY, b.minY))
        let all = area(a) + area(b) - both
        return all > 0 ? both / all : 0
    }
}
