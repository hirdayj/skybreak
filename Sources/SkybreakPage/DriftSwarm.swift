import Foundation

/// The specks around the island: dust that a slow, turning wind carries along, in fine streaks. No light goes round and nothing
/// lines up. The same flow as in the README's film (`design/options-src/swarm.tsx`), and it looks the same however long it runs:
/// left alone, such a wind sweeps dust into a few thin lines, so each speck fades out after a while and comes back somewhere else.
public struct DriftSwarm: Sendable {
    /// `place`: from the middle in points, down is more, then how far its streak reaches back. `look`: how strong, and how blue.
    public struct Speck: Sendable {
        public var place: SIMD4<Float>
        public var look: SIMD4<Float>

        public init(place: SIMD4<Float> = .zero, look: SIMD4<Float> = .zero) {
            self.place = place
            self.look = look
        }
    }

    private struct Grain: Sendable {
        var x: Float = 0, y: Float = 0, vx: Float = 0, vy: Float = 0
        var age: Float, life: Float
        let reach: Float, strength: Float

        mutating func land() {
            let way = Float.random(in: 0..<2 * .pi)
            x = cos(way) * reach
            y = sin(way) * reach
            vx = 0
            vy = 0
        }
    }

    public static let count = 3_000
    private var grains: [Grain]
    private var wind = Float.random(in: 0..<10), speed: Float = 1, loud: Float = 0, awake: Float = 0

    public init() {
        grains = (0..<Self.count).map { _ in
            var grain = Grain(age: .random(in: 0..<16_000), life: .random(in: 16_000..<36_000), reach: pow(.random(in: 0..<1), 0.7) * 1.08, strength: .random(in: 0.12..<0.62))
            grain.land()
            return grain
        }
        // It is on its way already when it first shows.
        for _ in 0..<60 { step(ms: 33, hearing: 0, working: 0, level: 0) }
    }

    /// `hearing` and `working` go from 0 to 1. Both let it drift faster, and the voice makes it swell.
    public mutating func step(ms: Double, hearing: Double, working: Double, level: Double) {
        let ms = Float(min(max(ms, 0), 50)), f = ms / 16.7, hearing = Float(hearing), working = Float(working)
        speed += (1 + 1.2 * working + 0.4 * hearing - speed) * (1 - pow(0.96, f))
        awake = min(1, max(hearing, working))
        let goal = Float(min(1, max(0, level))) * hearing
        loud += (goal - loud) * min(1, (goal > loud ? 0.25 : 0.09) * f)
        wind += ms * 0.00016 * speed
        // After hours the numbers would get too coarse. This is where all of its waves come round together.
        if wind > 40 * .pi { wind -= 40 * .pi }
        let t = wind, pace = speed, ease = 1 - pow(0.92, f)
        grains.withUnsafeMutableBufferPointer { grains in
            for i in grains.indices {
                var g = grains[i]
                let x = g.x * 1.15, y = g.y * 1.15
                let a = 2.3 * x + t, b = 2.9 * y - t * 0.8, c = 3.7 * x - 2.6 * y + t * 0.6, d = 1.3 * x + 4.1 * y - t * 0.45
                let cosC = cos(c), cosD = cos(d)
                let u = -2.9 * sin(a) * sin(b) - 1.43 * cosC + 1.435 * cosD
                let v = -(2.3 * cos(a) * cos(b) + 2.035 * cosC + 0.455 * cosD)
                var toX = (u * 0.00085 - g.y * 0.0005) * pace, toY = (v * 0.00085 + g.x * 0.0005) * pace
                let far = max(0.001, (g.x * g.x + g.y * g.y).squareRoot())
                if far > g.reach {
                    toX -= g.x / far * (far - g.reach) * 0.004
                    toY -= g.y / far * (far - g.reach) * 0.004
                }
                g.vx += (toX - g.vx) * ease
                g.vy += (toY - g.vy) * ease
                g.x += g.vx * f
                g.y += g.vy * f
                g.age += ms * pace
                if g.age > g.life {
                    g.age = 0
                    g.land()
                }
                grains[i] = g
            }
        }
    }

    /// Where they are now, around something that reaches this far from its middle.
    public func write(to specks: UnsafeMutablePointer<Speck>, across: Float, down: Float) {
        let swell: Float = 1 + 0.2 * loud, quick: Float = min(1, max(0, (speed - 1) / 0.4))
        let strong: Float = (1 + 0.25 * quick) * (1 + 0.9 * loud)
        for i in grains.indices {
            let g = grains[i], far = (g.x * g.x + g.y * g.y).squareRoot()
            var alpha = g.strength * strong * min(1, max(0, min(g.age, g.life - g.age) / 1_500))
            if far > 0.8 { alpha *= max(0, 1 - (far - 0.8) / 0.45) }
            var backX = g.vx * across * 1.4, backY = g.vy * down * 1.4
            let long = (backX * backX + backY * backY).squareRoot()
            if long > 9 {
                backX *= 9 / long
                backY *= 9 / long
            }
            let blue: Float = i % 12 == 0 ? 1 : i % 3 == 0 ? awake : 0
            specks[i] = Speck(place: SIMD4(g.x * across * swell, g.y * down * swell, backX, backY), look: SIMD4(min(1, alpha), blue, 0, 0))
        }
    }
}
