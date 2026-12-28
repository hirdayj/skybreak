import CloudglideCore
import CloudglideMacOS
import CoreGraphics
import Foundation

var ownSoundTests: [(String, () async throws -> Void)] { [
    ("Own sound: a video is taken out, and a voice over it stays", testVideoIsTakenOut),
    ("Own sound: with nothing playing nothing is changed", testNothingIsChanged),
    ("Own sound: late, missing and shifted sound never holds up the microphone", testOwnSoundInTime),
    ("Own sound: any size and any time, and no sound goes missing", testAnySize),
    ("Own sound: it never makes Skybreak slower", testNeverSlower),
    ("Own sound: caught for real from another app", testCatchesRealSound)
] }

/// A room, a voice and a video, all made up from numbers, so every run is the same.
enum MadeUpRoom {
    static let rate = 16_000

    struct Dice {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 23) - 1
        }
    }

    /// Something with the pitch, the vowels and the gaps of a voice.
    static func voice(_ seconds: Double, pitch: Double, seed: UInt64) -> [Float] {
        var dice = Dice(state: seed), out: [Float] = [], phase = 0.0
        while out.count < Int(seconds * Double(rate)) {
            let long = Int((0.16 + 0.05 * Double(dice.next())) * Double(rate)), first = 500 + 200 * Double(dice.next()), second = 1_600 + 500 * Double(dice.next())
            let tone = pitch * (1 + 0.15 * Double(dice.next()))
            for i in 0..<long {
                phase += tone / Double(rate)
                var sum = 0.0
                for k in 1...14 {
                    let hz = tone * Double(k)
                    let a = (hz - first) / 160, b = (hz - second) / 250
                    let loud = exp(-a * a) + 0.6 * exp(-b * b) + 0.03
                    sum += loud * sin(2 * Double.pi * phase * Double(k))
                }
                let rise = pow(sin(Double.pi * Double(i) / Double(long)), 0.6)
                out.append(Float(sum * rise * 0.1))
            }
            out += [Float](repeating: 0, count: Int((0.03 + 0.02 * Double(dice.next())) * Double(rate)))
        }
        return Array(out.prefix(Int(seconds * Double(rate))))
    }

    /// From small speakers, which distort a little, through a room to the microphone.
    static func echo(of sound: [Float], late: Int = 480, loud: Float = 0.25, seed: UInt64 = 7) -> [Float] {
        var dice = Dice(state: seed)
        var way: [(Int, Float)] = [(late, 1)]
        for i in 1...60 {
            let after = late + 40 * i + Int(20 * dice.next())
            let much: Float = dice.next() * 0.5 * exp(-Float(i) / 14)
            way.append((after, much))
        }
        let bent: [Float] = sound.map { (x: Float) -> Float in tanh(x * 2) / 2 }
        var out = [Float](repeating: 0, count: sound.count)
        for (after, much) in way { for i in after..<sound.count { out[i] += bent[i - after] * much * loud } }
        return out
    }

    static func power(_ sound: ArraySlice<Float>) -> Float {
        var sum: Float = 0
        for x in sound { sum += x * x }
        return 10 * log10(sum / Float(max(1, sound.count)) + 1e-12)
    }

    /// Like the app: the microphone in pieces of 100 ms, and what plays in pieces of 20 ms that come a little later.
    static func clean(_ heard: [Float], playing: [Float], delay: Double = 0, comesAfter: Double = 0.03) -> [Float] {
        var remover = OwnSoundRemover(), out: [Float] = [], sent = 0, given = 0
        remover.start(speakerDelay: delay)
        for start in stride(from: 0, to: heard.count, by: 320) {
            let now = Double(start + 320) / Double(rate)
            while sent < playing.count, Double(sent + 320) / Double(rate) + comesAfter <= now + 1e-9 {
                remover.plays(Array(playing[sent..<min(playing.count, sent + 320)]), at: Double(sent) / Double(rate))
                sent += 320
            }
            out += remover.advance(now: now)
            // The last piece is as short as it is.
            if (start + 320) % 1_600 == 0 || start + 320 >= heard.count {
                let end = min(heard.count, start + 320)
                out += remover.hears(Array(heard[given..<end]), at: Double(given) / Double(rate), now: now)
                given = end
            }
        }
        return out + remover.stop()
    }

    /// How many pieces of speech the app's own detector finds.
    static func sentences(_ sound: [Float]) -> Int {
        var detector = SpeechVADEngine(), found = 0
        for start in stride(from: 0, through: sound.count - 160, by: 160) {
            for case .speechStarted in detector.processFrame(sound[start..<(start + 160)], timestampMs: Double(start) / 16).events { found += 1 }
        }
        return found
    }
}

private func testVideoIsTakenOut() async throws {
    let second = MadeUpRoom.rate
    let video = MadeUpRoom.voice(12, pitch: 190, seed: 3), echo = MadeUpRoom.echo(of: video)
    var dice = MadeUpRoom.Dice(state: 11)
    let noise = video.indices.map { _ in dice.next() * 0.0005 }
    let said = MadeUpRoom.voice(2, pitch: 115, seed: 5).map { $0 * 0.4 }
    var owner = [Float](repeating: 0, count: video.count)
    for i in said.indices { owner[7 * second + i] = said[i] }

    let alone = zip(echo, noise).map { $0 + $1 }
    let before = MonotonicClock.nowMs()
    let quiet = MadeUpRoom.clean(alone, playing: video)
    let took = MonotonicClock.nowMs() - before
    let was = MadeUpRoom.power(alone[(2 * second)...]), now = MadeUpRoom.power(quiet[(2 * second)...])
    print("      a video: \(Int(was)) dB before, \(Int(now)) dB after. \(MadeUpRoom.sentences(alone)) sentences heard before, \(MadeUpRoom.sentences(quiet)) after. 12 s took \(Int(took)) ms")
    try expectEqual(quiet.count, alone.count, "sound went missing")
    try expect(MadeUpRoom.sentences(alone) > 0, "the test says nothing: the video wasn't heard to begin with")
    try expect(was - now > 18, "too much is left of the video")
    // The very first seconds with new speakers are for learning the room. After that nothing may count.
    try expect(MadeUpRoom.sentences(quiet) <= 1, "too much of the first seconds counts as speech")
    try expectEqual(MadeUpRoom.sentences(Array(quiet[(3 * second)...])), 0, "the video still counts as speech")

    let both = MadeUpRoom.clean(zip(alone, owner).map { $0 + $1 }, playing: video)
    let there = (7 * second)..<(9 * second)
    let error = zip(both[there], owner[there]).map { $0 - $1 }
    let voice = MadeUpRoom.power(owner[there]), wrong = MadeUpRoom.power(error[...])
    print("      a voice over it: \(Int(voice)) dB, and \(Int(voice - wrong)) dB above everything that isn't it")
    try expect(voice - wrong > 6, "the voice was damaged")
    try expect(MadeUpRoom.sentences(both) > 0, "the owner wasn't heard over the video")

    // Speakers that play late, such as Bluetooth ones, when macOS says so.
    let far = MadeUpRoom.clean(zip(MadeUpRoom.echo(of: video, late: 480 + 5_600), noise).map { $0 + $1 }, playing: video, delay: 0.35)
    try expect(was - MadeUpRoom.power(far[(3 * second)...]) > 15, "late speakers aren't known")

    // Headphones: something plays, and the microphone hears none of it.
    let private_ = MadeUpRoom.clean(zip(owner, noise).map { $0 + $1 }, playing: video)
    let harm = zip(private_[there], owner[there]).map { $0 - $1 }
    try expect(voice - MadeUpRoom.power(harm[...]) > 12, "with headphones the voice is damaged")
}

/// Pieces of any length, clocks that drift, gaps, jumps, other speakers in the middle, and starts and stops. Nothing may crash,
/// and as much has to come out as went in.
private func testAnySize() async throws {
    let sound = MadeUpRoom.voice(3, pitch: 170, seed: 13)
    for seed in 1...60 {
        var dice = MadeUpRoom.Dice(state: UInt64(seed) &* 7_919), remover = OwnSoundRemover(), now = 1_000.0, came = 0, went = 0
        func any(_ most: Int) -> Int { min(most, Int((dice.next() + 1) / 2 * Float(most + 1))) }
        for _ in 0..<150 {
            now += Double(any(60)) / 1_000
            switch any(11) {
            case 0: remover.start(speakerDelay: [0, 0.02, 0.35, 2, -1, 9][any(5)])
            case 1: went += remover.stop().count
            case 2...6:
                let from = any(40_000), length = any(5_000)
                remover.plays(Array(sound[from..<(from + length)]), at: now + Double(dice.next()) * (any(9) == 0 ? 3 : 0.03))
                went += remover.advance(now: now).count
            default:
                let from = any(40_000), length = any(5_000)
                came += length
                let out = remover.hears(Array(sound[from..<(from + length)]), at: now + Double(dice.next()) * (any(9) == 0 ? 3 : 0.02), now: now)
                went += out.count
                try expect(out.allSatisfy(\.isFinite), "run \(seed): something that is no sound")
            }
        }
        went += remover.stop().count
        try expectEqual(went, came, "run \(seed): sound went missing, or came twice")
    }
}

/// When the end of the sentence is noticed, in seconds, by the app's own detector. `playing` nil: straight from the microphone.
private func noticed(_ heard: [Float], playing: [Float]?, after: Double) -> Double? {
    var remover = OwnSoundRemover(), detector = SpeechVADEngine(), waiting: [Float] = [], sent = 0
    if playing != nil { remover.start(speakerDelay: 0) }
    for start in stride(from: 0, to: heard.count - 319, by: 320) {
        let now = Double(start + 320) / 16_000
        // What plays is there 30 ms after it was played.
        if let playing { while Double(sent + 320) / 16_000 + 0.03 <= now + 1e-9, sent + 320 <= playing.count {
            remover.plays(Array(playing[sent..<(sent + 320)]), at: Double(sent) / 16_000)
            sent += 320
        } }
        waiting += remover.advance(now: now) + remover.hears(Array(heard[start..<(start + 320)]), at: now - 0.02, now: now)
        while waiting.count >= 160 {
            for case .utteranceCompleted in detector.processFrame(waiting.prefix(160), timestampMs: now * 1_000).events where now > after { return now }
            waiting = Array(waiting.dropFirst(160))
        }
    }
    return nil
}

private func testNeverSlower() async throws {
    // The owner says one sentence after 14 seconds.
    let said = MadeUpRoom.voice(1.5, pitch: 115, seed: 5).map { $0 * 0.4 }, quiet = [Float](repeating: 0, count: 14 * 16_000)
    let heard = quiet + said + [Float](repeating: 0, count: 4 * 16_000)
    let video = MadeUpRoom.voice(Double(heard.count) / 16_000, pitch: 190, seed: 3)
    func end(_ heard: [Float], _ playing: [Float]?) -> Double { noticed(heard, playing: playing, after: 15.5) ?? 99 }
    let plain = end(heard, nil), silent = end(heard, [Float](repeating: 0, count: heard.count)), headphones = end(heard, video)
    let loud = zip(heard, MadeUpRoom.echo(of: video)).map { $0 + $1 }
    let before = end(loud, nil), now = end(loud, video)
    func after(_ time: Double) -> String { time > 90 ? "not within 4 s" : "\(Int((time - 15.5) * 1_000)) ms" }
    print("      end of a sentence noticed after \(after(plain)). An app that plays silence: \(after(silent)). A video in headphones: \(after(headphones))")
    print("      a video on the speakers: \(after(before)) before, \(after(now)) now")
    try expectEqual(silent, plain, "an app that only plays silence makes it slower")
    try expectEqual(headphones, plain, "headphones make it slower")
    try expect(now < before, "with a video on the speakers it got slower")
    try expect(now - plain <= 0.0801, "taking the video out costs more than it may")

    // The time it takes on this Mac.
    let long = MadeUpRoom.voice(12, pitch: 190, seed: 3), echo = MadeUpRoom.echo(of: long)
    var filter = OwnSoundFilter(), begin = MonotonicClock.nowMs()
    for at in stride(from: 0, to: long.count - 127, by: 128) { _ = filter.clean(echo[at..<(at + 128)], played: long[at..<(at + 128)]) }
    let took = MonotonicClock.nowMs() - begin
    begin = MonotonicClock.nowMs()
    for _ in 0..<40 { _ = Speakers.anotherAppPlays() }
    let look = (MonotonicClock.nowMs() - begin) / 40
    print("      taking it out: \(String(format: "%.2f", took / 120))% of one processor core. Looking whether something plays: \(String(format: "%.3f", look)) ms, 4 times a second")
    try expect(took < 360, "it takes more than 3% of a processor core")
    try expect(look < 5, "looking takes too long")
}

private func testNothingIsChanged() async throws {
    let sound = MadeUpRoom.voice(1, pitch: 120, seed: 9)
    var remover = OwnSoundRemover()
    try expectEqual(remover.hears(sound, at: 5, now: 5), sound)
    try expectEqual(remover.stop(), [])
    // On and off again: everything is there once, and in order.
    remover.start(speakerDelay: 0)
    remover.plays([Float](repeating: 0, count: 16_000), at: 6)
    let out = remover.hears(sound, at: 6, now: 7) + remover.stop()
    try expectEqual(out.count, sound.count)
    try expect(zip(out, sound).allSatisfy { abs($0 - $1) < 0.001 }, "silence changed the voice")
    try expectEqual(remover.hears(sound, at: 7, now: 8), sound)
}

private func testOwnSoundInTime() async throws {
    let video = MadeUpRoom.voice(4, pitch: 190, seed: 3), echo = MadeUpRoom.echo(of: video)
    // Nothing of it ever arrives: heard as it is, no later than the longest wait.
    var remover = OwnSoundRemover()
    remover.start(speakerDelay: 0)
    var given = 0
    for start in stride(from: 0, to: 32_000, by: 1_600) {
        let now = Double(start + 1_600) / 16_000
        given += remover.hears(Array(echo[start..<(start + 1_600)]), at: Double(start) / 16_000, now: now).count
        try expect(Double(start + 1_600 - given) / 16_000 < 0.17, "the microphone waits for something that never comes")
    }
    // Times that make no sense, a gap, and a jump back.
    remover.plays(Array(video.prefix(320)), at: .nan)
    remover.plays(Array(video.prefix(320)), at: 1e9)
    remover.plays(Array(video.prefix(320)), at: 2)
    remover.plays(Array(video.prefix(320)), at: 2.5)
    remover.plays([], at: 3)
    let more = remover.hears(Array(echo.prefix(16_000)), at: 100, now: 101) + remover.stop()
    try expectEqual(given + more.count, 48_000, "sound went missing")
    try expect(more.allSatisfy(\.isFinite))
}

/// Plays a sound that nobody can hear, with another program, and looks whether it is caught. No microphone.
private func testCatchesRealSound() async throws {
    guard CGPreflightScreenCaptureAccess() else { return print("      left out: Terminal may not record the screen and the sound here") }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-own-sound-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: file) }
    let sound = MadeUpRoom.voice(6, pitch: 190, seed: 3).map { Int16(max(-1, min(1, $0)) * 32_000) }
    func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    var wave = Data("RIFF".utf8)
    wave.append(little(UInt32(36 + 2 * sound.count)))
    wave.append(Data("WAVEfmt ".utf8))
    wave.append(little(UInt32(16)))
    for value: UInt16 in [1, 1] { wave.append(little(value)) }
    for value: UInt32 in [16_000, 32_000] { wave.append(little(value)) }
    for value: UInt16 in [2, 16] { wave.append(little(value)) }
    wave.append(Data("data".utf8))
    wave.append(little(UInt32(2 * sound.count)))
    for sample in sound { wave.append(little(sample)) }
    try wave.write(to: file)

    let capture = OwnSoundCapture()
    capture.begin { _ in }
    defer { capture.end() }
    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = ["-v", "0.002", file.path]
    try player.run()
    defer { player.terminate() }
    let began = MonotonicClock.nowMs()
    var first: Double?
    while MonotonicClock.nowMs() - began < 5_000 {
        try await Task.sleep(for: .milliseconds(20))
        if first == nil, capture.soFar.loudest > 0 { first = MonotonicClock.nowMs() - began }
    }
    let caught = capture.soFar
    print("      caught \(String(format: "%.1f", caught.seconds)) s, first after \(first.map { String(Int($0)) } ?? "never") ms, loudest \(caught.loudest), at most \(Int(caught.latest * 1_000)) ms after it was played")
    try expect(caught.loudest > 0, "nothing was caught of what another app plays")
    try expect(caught.latest > 0 && caught.latest < 0.5, "its clock isn't the microphone's")
}
