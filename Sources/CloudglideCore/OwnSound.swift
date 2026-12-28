import Foundation

/// Takes what the Mac plays out of what the microphone hears, so that a video never gives a request.
///
/// The Mac knows exactly what it plays. What the microphone gets of it is the same sound, later, quieter and with the room in it.
/// A filter learns that way from the speakers to the microphone, and what it expects is subtracted. A person who talks at the same
/// time isn't in what the Mac plays, so their voice stays. What the filter can't explain, because small speakers distort, is
/// turned down after that, only in the pitches where it is.
///
/// The first part is a known method: a frequency-domain Kalman filter in blocks (Enzner and Vary, 2006; Kuech and others, 2014).
/// Written from the papers, no code copied. It needs no switch for "somebody talks", which is where simpler ones go wrong.
public struct OwnSoundFilter: Sendable {
    /// 8 ms at 16 kHz.
    public static let block = 128
    private static let bins = block + 1
    /// 384 ms: from the speakers through the room to the microphone, echoes in the room included.
    private static let parts = 48
    /// How quickly the room may change: a lid, a hand, the volume keys.
    private static let keeps: Float = 0.9995
    private static let quietest: Float = 0.03
    /// 190 to 3,500 Hz, where voices are.
    private static let voices = 3..<56

    private var fft = SmallFFT(size: 256)
    // One after the other: 48 parts with 129 pitches each. The newest part is at `newest`, and the older ones follow.
    private var playedRe, playedIm, wayRe, wayIm, unsure: [Float]
    private var newest = 0
    private var turn = 0
    private var lastPlayed = [Float](repeating: 0, count: block)
    private var others = [Float](repeating: 1e-3, count: bins)

    // What is turned down afterwards.
    private let window: [Float] = (0..<256).map { Float((0.5 - 0.5 * cos(2 * Double.pi * Double($0) / 256)).squareRoot()) }
    private var lastRest = [Float](repeating: 0, count: block), lastEcho = [Float](repeating: 0, count: block), overlap = [Float](repeating: 0, count: block)
    private var unsureEcho = [Float](repeating: 0, count: bins), echoPeak = [Float](repeating: 0, count: bins)
    private var echoMean = [Float](repeating: 0, count: bins), restMean = [Float](repeating: 0, count: bins)
    private var share = [Float](repeating: 1, count: bins), gain = [Float](repeating: 1, count: bins)
    private var restLoud: Float = 0, echoLoud: Float = 0, all: Float = 1
    /// Blocks with sound in them so far. In the first seconds with new speakers little is known, so more is turned down.
    private var learnedFrom = 0

    /// How loud the echo was at most lately, as the app's voice detector would hear it.
    private var lately: Float = 0, atMost: Float = 0
    /// Whether the microphone hears the speakers at all. Not with headphones, and not when it is too quiet to count as speech.
    /// Speakers count until two seconds of sound have shown it.
    public var isHeard: Bool { learnedFrom > 0 && (learnedFrom < 250 || atMost > 0.002) }

    public init() {
        let all = Self.parts * Self.bins
        (playedRe, playedIm, wayRe, wayIm) = ([Float](repeating: 0, count: all), [Float](repeating: 0, count: all), [Float](repeating: 0, count: all), [Float](repeating: 0, count: all))
        // Early sound is louder than what the room gives back later.
        unsure = (0..<all).map { 0.03 * Float(exp(-0.1 * Double($0 / Self.bins))) }
    }

    /// After a break. What was learned about the room stays.
    public mutating func rest() {
        for i in playedRe.indices { playedRe[i] = 0; playedIm[i] = 0 }
        for i in 0..<Self.block { lastPlayed[i] = 0; lastRest[i] = 0; lastEcho[i] = 0; overlap[i] = 0 }
        for k in 0..<Self.bins { unsureEcho[k] = 0; echoPeak[k] = 0; echoMean[k] = 0; restMean[k] = 0; gain[k] = 1 }
        (restLoud, echoLoud, all) = (0, 0, 1)
    }

    /// One block of each, from the same moment. What comes back is one block older: the sound of the call before.
    public mutating func clean(_ heard: ArraySlice<Float>, played: ArraySlice<Float>) -> [Float] {
        let n = Self.block, bins = Self.bins, parts = Self.parts, scale = 1 / Float(2 * n)
        precondition(heard.count == n && played.count == n)
        newest = (newest + parts - 1) % parts
        var re = lastPlayed + played, im = [Float](repeating: 0, count: 2 * n)
        lastPlayed = Array(played)
        fft.run(&re, &im)
        for k in 0..<bins { playedRe[newest * bins + k] = re[k]; playedIm[newest * bins + k] = im[k] }

        // Taken out while they are worked on, so that nothing is copied.
        let first = newest
        var learned: [Float] = [], learnedIm: [Float] = [], doubts: [Float] = []
        swap(&learned, &wayRe)
        swap(&learnedIm, &wayIm)
        swap(&doubts, &unsure)

        // What the microphone should hear of it, and how unsure that is.
        var echoRe = [Float](repeating: 0, count: bins), echoIm = echoRe, doubt = echoRe
        playedRe.withUnsafeBufferPointer { xr in playedIm.withUnsafeBufferPointer { xi in
        learned.withUnsafeBufferPointer { wr in learnedIm.withUnsafeBufferPointer { wi in doubts.withUnsafeBufferPointer { p in
            for part in 0..<parts {
                let x = (first + part) % parts * bins, w = part * bins
                for k in 0..<bins {
                    let a = xr[x + k], b = xi[x + k], c = wr[w + k], d = wi[w + k]
                    echoRe[k] += a * c - b * d
                    echoIm[k] += a * d + b * c
                    doubt[k] += (a * a + b * b) * p[w + k]
                }
            }
        }}}}}
        fill(&re, &im, echoRe, echoIm)
        fft.run(&re, &im)
        // Backwards is forwards with the sign of the pitches turned, which `fill` did.
        let echo = (0..<n).map { re[n + $0] * scale }
        var left = [Float](repeating: 0, count: n)
        for i in 0..<n { left[i] = heard[heard.startIndex + i] - echo[i] }

        // Learn from what is left.
        for i in 0..<n { re[i] = 0; re[n + i] = left[i]; im[i] = 0; im[n + i] = 0 }
        fft.run(&re, &im)
        var over = [Float](repeating: 0, count: bins)
        for k in 0..<bins {
            others[k] = 0.9 * others[k] + 0.1 * (re[k] * re[k] + im[k] * im[k])
            over[k] = 1 / (0.5 * doubt[k] + others[k] + 1e-9)
        }
        let keep = Self.keeps * Self.keeps
        var after = [Float](repeating: 0, count: bins)
        playedRe.withUnsafeBufferPointer { xr in playedIm.withUnsafeBufferPointer { xi in
        learned.withUnsafeMutableBufferPointer { wr in learnedIm.withUnsafeMutableBufferPointer { wi in doubts.withUnsafeMutableBufferPointer { p in
            for part in 0..<parts {
                let x = (first + part) % parts * bins, w = part * bins
                for k in 0..<bins {
                    let a = xr[x + k], b = xi[x + k], loud = a * a + b * b, step = p[w + k] * over[k]
                    wr[w + k] += step * (a * re[k] + b * im[k])
                    wi[w + k] += step * (a * im[k] - b * re[k])
                    let c = wr[w + k], d = wi[w + k]
                    p[w + k] = keep * (1 - 0.5 * step * loud) * p[w + k] + (1 - keep) * (c * c + d * d)
                    after[k] += loud * p[w + k]
                }
            }
        }}}}}
        swap(&learned, &wayRe)
        swap(&learnedIm, &wayIm)
        swap(&doubts, &unsure)
        // Each part only knows its own 8 ms. The first one is put right every time, the others take turns.
        shorten(0)
        shorten(1 + turn % (parts - 1))
        turn += 1
        if played.contains(where: { abs($0) > 0.002 }) {
            learnedFrom += 1
            lately = 0.92 * lately + 0.08 * echo.reduce(0) { $0 + $1 * $1 } / Float(n)
            atMost = max(lately.squareRoot(), 0.997 * atMost)
        }
        for k in 0..<bins { unsureEcho[k] = max(after[k], 0.8 * unsureEcho[k]) }
        return turnDown(left, echo)
    }

    /// Both halves of the pitches, from the one that is kept, with the sign turned for the way back.
    private func fill(_ re: inout [Float], _ im: inout [Float], _ halfRe: [Float], _ halfIm: [Float]) {
        let size = 2 * Self.block
        for k in 0...Self.block { re[k] = halfRe[k]; im[k] = -halfIm[k] }
        for k in 1..<Self.block { re[size - k] = halfRe[k]; im[size - k] = halfIm[k] }
        im[0] = 0
        im[Self.block] = 0
    }

    private mutating func shorten(_ part: Int) {
        let n = Self.block, at = part * Self.bins, scale = 1 / Float(2 * n)
        var re = [Float](repeating: 0, count: 2 * n), im = re
        fill(&re, &im, Array(wayRe[at..<(at + Self.bins)]), Array(wayIm[at..<(at + Self.bins)]))
        fft.run(&re, &im)
        for i in 0..<n { re[i] *= scale; re[n + i] = 0; im[i] = 0; im[n + i] = 0 }
        fft.run(&re, &im)
        for k in 0..<Self.bins { wayRe[at + k] = re[k]; wayIm[at + k] = im[k] }
    }

    private mutating func turnDown(_ left: [Float], _ echo: [Float]) -> [Float] {
        let n = Self.block, bins = Self.bins, scale = 1 / Float(2 * n)
        // Two real sounds in one go: what is left, and the echo.
        var re = lastRest + left, im = lastEcho + echo
        lastRest = left
        lastEcho = echo
        for i in 0..<(2 * n) { re[i] *= window[i]; im[i] *= window[i] }
        fft.run(&re, &im)
        var restRe = [Float](repeating: 0, count: bins), restIm = restRe, power = restRe, echoNow = restRe
        for k in 0..<bins {
            let m = (2 * n - k) % (2 * n)
            restRe[k] = 0.5 * (re[k] + re[m])
            restIm[k] = 0.5 * (im[k] - im[m])
            let a = 0.5 * (im[k] + im[m]), b = 0.5 * (re[m] - re[k]), heard = a * a + b * b
            power[k] = restRe[k] * restRe[k] + restIm[k] * restIm[k]
            echoNow[k] = heard
            echoPeak[k] = max(heard, 0.8 * echoPeak[k])
            restMean[k] = 0.7 * restMean[k] + 0.3 * power[k]
            echoMean[k] = 0.7 * echoMean[k] + 0.3 * heard
        }
        let careful = 1 + 10 * exp(-Float(learnedFrom) / 250)
        var nowRest: Float = 0, nowEcho: Float = 0
        for k in 0..<bins {
            var rest: Float = 0, heard: Float = 0
            for near in max(0, k - 2)...min(bins - 1, k + 2) { rest += restMean[near]; heard += echoMean[near] }
            // The smallest share that was left of the echo lately. A voice only ever makes it larger, so it rises slowly.
            if heard * 0.2 > 1e-5 {
                let now = rest / (heard + 5e-7)
                share[k] = min(4, max(1e-3, now < share[k] ? 0.7 * share[k] + 0.3 * now : min(share[k] * 1.01, now)))
            }
            let much = 1 - (3 * share[k] * echoPeak[k] + careful * unsureEcho[k]) / (power[k] + 1e-9)
            let wanted = min(1, max(Self.quietest * Self.quietest, much)).squareRoot()
            // Quick to let a voice through.
            gain[k] = wanted > gain[k] ? 0.5 * gain[k] + 0.5 * wanted : 0.2 * gain[k] + 0.8 * wanted
            if Self.voices.contains(k) {
                nowRest += power[k] * gain[k] * gain[k]
                nowEcho += echoNow[k]
            }
        }
        // Next to nothing left of something loud is no voice, only crumbs of the echo.
        restLoud = 0.6 * restLoud + 0.4 * nowRest
        echoLoud = max(0.6 * echoLoud + 0.4 * nowEcho, 0.9 * echoLoud)
        let much = min(1, max(0.1, restLoud / (0.1 * echoLoud + 1e-9)))
        all = much > all ? 0.4 * all + 0.6 * much : 0.3 * all + 0.7 * much
        for k in 0..<bins {
            restRe[k] *= gain[k] * all
            restIm[k] *= gain[k] * all
        }
        fill(&re, &im, restRe, restIm)
        fft.run(&re, &im)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            out[i] = overlap[i] + re[i] * scale * window[i]
            overlap[i] = re[n + i] * scale * window[n + i]
        }
        return out
    }
}

/// The usual fast Fourier transform, for one size. Small enough that it needs no library, so Linux can check it too.
struct SmallFFT: Sendable {
    private let size: Int
    private let swaps: [(Int, Int)]
    private let cosines: [Float], sines: [Float]

    init(size: Int) {
        precondition(size > 1 && size & (size - 1) == 0)
        self.size = size
        var swaps: [(Int, Int)] = [], j = 0
        for i in 1..<size {
            var bit = size >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { swaps.append((i, j)) }
        }
        self.swaps = swaps
        cosines = (0..<(size / 2)).map { Float(cos(-2 * Double.pi * Double($0) / Double(size))) }
        sines = (0..<(size / 2)).map { Float(sin(-2 * Double.pi * Double($0) / Double(size))) }
    }

    func run(_ re: inout [Float], _ im: inout [Float]) {
        precondition(re.count == size && im.count == size)
        re.withUnsafeMutableBufferPointer { re in im.withUnsafeMutableBufferPointer { im in
        cosines.withUnsafeBufferPointer { cosines in sines.withUnsafeBufferPointer { sines in
            for (a, b) in swaps { re.swapAt(a, b); im.swapAt(a, b) }
            var half = 1
            while half < size {
                let stride = size / (2 * half)
                var start = 0
                while start < size {
                    for i in 0..<half {
                        let c = cosines[i * stride], s = sines[i * stride], a = start + i, b = a + half
                        let x = re[b] * c - im[b] * s, y = re[b] * s + im[b] * c
                        re[b] = re[a] - x
                        im[b] = im[a] - y
                        re[a] += x
                        im[a] += y
                    }
                    start += 2 * half
                }
                half *= 2
            }
        }}}}
    }
}

/// Puts the microphone and what the Mac plays side by side, by the clock, and gives back the microphone without it.
///
/// It must never make Skybreak slower. While nothing plays, and also while something plays that the microphone doesn't hear, such as
/// with headphones, the sound goes straight through, untouched and without a wait. The filter only listens along then.
public struct OwnSoundRemover: Sendable {
    private static let rate = 16_000.0
    /// The clocks of two devices are never quite the same, so what is played is taken a little early.
    private static let early = 0.008
    /// As long as what is played hasn't arrived yet, the microphone waits for it, but never longer than this. Skybreak must not
    /// get slower: this and the 8 ms of one block are all it may ever cost, and only while something plays.
    static let mostWait = 0.05
    /// Kept for speakers that play late, such as AirPlay.
    private static let mostKept = 4.0

    private var filter = OwnSoundFilter()
    private var heard: [Float] = [], heardAt = 0.0
    private var played: [Float] = [], playedAt = 0.0
    private var drift = 0.0
    /// The filter still holds the last block.
    private var holds = false
    /// As it was heard, from `given` on. Counted in samples since the start: what was given back, and what the filter gives next.
    private var untouched: [Float] = []
    private var given = 0, cleanAt = 0

    public private(set) var isOn = false
    /// How long the speakers need for a sound, as macOS says.
    public private(set) var speakerDelay = 0.0

    public init() {}

    /// Something began to play.
    public mutating func start(speakerDelay: Double) {
        let delay = min(3, max(0, speakerDelay))
        // Other speakers are another way to the microphone.
        if abs(delay - self.speakerDelay) > 0.002 { filter = OwnSoundFilter() } else if !isOn { filter.rest() }
        self.speakerDelay = delay
        guard !isOn else { return }
        (isOn, holds, played, drift) = (true, false, [], 0)
        (heard, untouched, given, cleanAt) = ([], [], 0, 0)
    }

    /// Nothing plays any more. What was still waiting comes back.
    public mutating func stop() -> [Float] {
        guard isOn else { return [] }
        var out = advance(now: .infinity)
        if holds {
            let n = OwnSoundFilter.block, nothing = [Float](repeating: 0, count: n)
            out += take(filter.clean(nothing[...], played: nothing[...]))
        }
        out += untouched
        (isOn, holds, played, heard, untouched) = (false, false, [], [], [])
        return out
    }

    /// What the Mac plays, and when its first sample was. Seconds on the Mac's own clock.
    public mutating func plays(_ samples: [Float], at time: Double) {
        guard isOn, !samples.isEmpty, time.isFinite else { return }
        let end = playedAt + Double(played.count) / Self.rate
        if played.isEmpty || time < end - 0.05 || time > end + 1 {
            played = samples
            playedAt = time
            drift = 0
        } else {
            let gap = time - end
            if gap > 0.02 {
                played += [Float](repeating: 0, count: Int(gap * Self.rate))
                drift = 0
            } else {
                // One late buffer means nothing. When all of them are late, the clocks have moved apart.
                drift = 0.95 * drift + 0.05 * gap
                if abs(drift) > 0.004 {
                    if drift > 0 { played += [Float](repeating: 0, count: Int(drift * Self.rate)) } else { played.removeLast(min(played.count, Int(-drift * Self.rate))) }
                    drift = 0
                }
            }
            played += samples
        }
        let much = played.count - Int(Self.mostKept * Self.rate)
        if much > Int(Self.rate) {
            played.removeFirst(much)
            playedAt += Double(much) / Self.rate
        }
    }

    /// What the microphone heard, and when. Comes back clean, a few milliseconds later.
    public mutating func hears(_ samples: [Float], at time: Double, now: Double) -> [Float] {
        guard isOn else { return samples }
        // Its buffers follow each other, so their times only count when there was a gap.
        let end = heardAt + Double(heard.count) / Self.rate
        if heard.isEmpty && !holds || abs(time - end) > 0.02 { heardAt = time - Double(heard.count) / Self.rate }
        heard += samples
        untouched += samples
        return advance(now: now)
    }

    /// Whatever can be done now. Also asked when something that is played arrives.
    public mutating func advance(now: Double) -> [Float] {
        guard isOn else { return [] }
        let n = OwnSoundFilter.block, length = Double(n) / Self.rate
        var out: [Float] = [], used = 0
        while heard.count - used >= n {
            let start = heardAt + Double(used) / Self.rate
            let from = Int(((start - speakerDelay + Self.early - playedAt) * Self.rate).rounded())
            if played.isEmpty || from + n > played.count, now - (start + length) < Self.mostWait { break }
            var other = [Float](repeating: 0, count: n)
            if !played.isEmpty { for i in max(0, -from)..<max(max(0, -from), min(n, played.count - from)) { other[i] = played[from + i] } }
            let clean = filter.clean(heard[used..<(used + n)], played: other[...])
            // The first block that comes out was never put in.
            if holds { out += take(clean) }
            holds = true
            used += n
        }
        if used > 0 {
            heard.removeFirst(used)
            heardAt += Double(used) / Self.rate
        }
        if !filter.isHeard {
            out += untouched
            given += untouched.count
            untouched = []
        }
        return out
    }

    /// A clean piece, without what was already given back as it was.
    private mutating func take(_ clean: [Float]) -> [Float] {
        let new = min(clean.count, max(0, cleanAt + clean.count - given))
        cleanAt += clean.count
        given += new
        untouched.removeFirst(min(new, untouched.count))
        return Array(clean.suffix(new))
    }
}
