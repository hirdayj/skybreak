import Foundation

/// Whether long work still gets anywhere. A job goes on for as long as it does, and not for a fixed number of steps.
/// Going round in circles looks like work too, so only a place that wasn't seen before in this job counts.
public struct Headway: Sendable {
    /// So many new places in one stretch, or the next one isn't worth it.
    static let enough = 3
    /// The end of it in any case, so that nothing runs all night.
    private let most: Int
    private var seen: Set<Int> = []
    private var fresh = 0
    public private(set) var looks = 0

    public init(most: Int) { self.most = most }

    /// `place`: what is there now and what was just done, as one number.
    public mutating func look(_ place: Int) {
        looks += 1
        if seen.insert(place).inserted { fresh += 1 }
    }

    /// Asked at the end of a stretch. True starts the next one.
    public mutating func goesOn() -> Bool {
        defer { fresh = 0 }
        return looks < most && fresh >= Self.enough
    }

    /// How long before the next try when a model doesn't answer in the middle of a job.
    public static func pauseMs(try number: Int, first: Int) -> Int {
        // 1.6 s, then 6, 26 and a minute from there on.
        var pause = first
        for _ in 0..<max(0, number) { pause = min(pause * 4, 60_000) }
        return pause
    }
}
