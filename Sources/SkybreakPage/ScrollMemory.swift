import CloudglideCore
import Foundation

/// Which way the last scroll went. "Keep scrolling" and "a bit more" name no direction, so they go on the same way.
public struct ScrollMemory: Sendable {
    public typealias Direction = DesktopRequest.ScrollDirection
    private var last: (way: Direction, atMs: Double)?
    /// "A bit more" alone only means scrolling right after a scroll.
    private static let fresh = 30_000.0

    public init() {}

    /// The request with its direction in it. Anything else comes back as it was.
    public func meant(_ request: String, now: Double = MonotonicClock.nowMs()) -> String {
        let words = PageRisk.words(request).filter { !["please", "ok", "okay", "yeah", "yes", "and", "now", "just", "then"].contains($0) }
        let line = words.joined(separator: " ")
        // "Keep scrolling up" is "scroll up".
        let ways = words.filter { ["up", "down", "left", "right"].contains($0) }
        if ways.count == 1, words.count > 2, words.contains("scrolling"), words.allSatisfy({ $0 == ways[0] || ["keep", "on", "continue", "scrolling", "further", "more"].contains($0) }) {
            return "scroll \(ways[0])"
        }
        guard let last else { return request }
        let names = Self.goingOn.contains(line), alone = now - last.atMs < Self.fresh && Self.alone.contains(line)
        return names || alone ? "scroll \(last.way.rawValue)" : request
    }

    /// Something else was asked for in between: then "a bit more" means that.
    public mutating func asked(_ request: String, now: Double = MonotonicClock.nowMs()) {
        if let way = Self.way(of: request) { last = (way, now) } else { last?.atMs = -.infinity }
    }

    /// What was done, also when a model did it: "Scroll up".
    public mutating func did(_ steps: [String], now: Double = MonotonicClock.nowMs()) {
        if let way = steps.last(where: { !$0.isEmpty }).flatMap(Self.way(of:)) { last = (way, now) }
    }

    private static func way(of words: String) -> Direction? {
        if case .scroll(let way, _)? = DesktopRequest.parse(words) { return way }
        // "Scroll to the top" went up, so there "keep scrolling" goes up too.
        if case .steps(let steps)? = PageCommand.parse(words), case .scroll(let dx, let dy)? = steps.last {
            return dy != 0 ? (dy > 0 ? .down : .up) : dx != 0 ? (dx > 0 ? .right : .left) : nil
        }
        return nil
    }

    private static let goingOn: Set<String> = [
        "keep scrolling", "keep on scrolling", "scroll more", "scroll some more", "scroll again", "scroll further", "scroll farther", "continue scrolling", "continue to scroll",
        "scroll a bit more", "scroll a little more", "scroll a little bit more", "scroll a bit", "scroll a little", "scroll a little bit", "scroll", "scroll on", "scroll once more",
        "sigue desplazando", "scroll mas"
    ]
    private static let alone: Set<String> = [
        "more", "a bit more", "a little more", "a little bit more", "some more", "again", "once more", "one more time", "further", "a bit further", "a little further",
        "keep going", "same again", "mas", "un poco mas", "otra vez"
    ]
}
