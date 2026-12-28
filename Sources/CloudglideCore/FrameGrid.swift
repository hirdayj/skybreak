import Foundation

/// A tiny grey copy of a picture, to see where on the screen something changed.
public struct FrameGrid: Sendable, Equatable {
    public static let columns = 96
    public static let rows = 60
    /// One grey value for each tile, line by line from the top left.
    public let tiles: [UInt8]

    /// Nil when the number of tiles is wrong.
    public init?(tiles: [UInt8]) {
        guard tiles.count == Self.columns * Self.rows else { return nil }
        self.tiles = tiles
    }

    /// How many tiles look different. A blinking cursor is one or two.
    public func changes(from other: FrameGrid, by least: Int = 10) -> Int {
        zip(tiles, other.tiles).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) >= least ? 1 : 0) }
    }

    /// Whether something around a point changed. `x` and `y` go from 0 to 1, `reach` is how far to look, in the same measure.
    public func changed(from other: FrameGrid, x: Double, y: Double, reachX: Double, reachY: Double, by least: Int = 14) -> Bool {
        let left = Self.tile(x - reachX, Self.columns), right = Self.tile(x + reachX, Self.columns)
        let top = Self.tile(y - reachY, Self.rows), bottom = Self.tile(y + reachY, Self.rows)
        for row in top...bottom {
            for column in left...right where abs(Int(tiles[row * Self.columns + column]) - Int(other.tiles[row * Self.columns + column])) >= least { return true }
        }
        return false
    }

    private static func tile(_ part: Double, _ count: Int) -> Int {
        guard part.isFinite else { return 0 }
        return min(count - 1, max(0, Int(part * Double(count))))
    }
}
