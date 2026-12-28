@preconcurrency import AVFoundation
import CloudglideCore
import CloudglideProviders
import Foundation
import SkybreakPage

/// How long it takes from the last sound to the first step, measured. The Mac says a fixed set of made-up sentences itself, and
/// they go through the app's own voice detector and its first voice model. The idea is from Freefall's `scripts/bench_speed.py`.
/// Downloads about half a GB, so it only runs when SKYBREAK_HEARING is set. On GitHub: [hearing] in the commit message.
///
/// Measured: when the detector is sure, and how long the voice model takes on this Mac. Counted from the app's own rules: the
/// extra wait. Made up, and the same before and after: 500 ms for the quick model's first step.
enum HearingBench {
    static var all: [(String, () async throws -> Void)] { [("The wake word in six voices", wake), ("A video on the Mac's own speakers", video), ("From the last sound to the first step", run), ("Short English stays English", short)] }

    private struct Clip {
        let text: String
        /// Needs no model.
        var exact = false
    }
    private static let clips = [
        Clip(text: "Scroll down", exact: true), Clip(text: "Go back", exact: true), Clip(text: "Double click here", exact: true),
        Clip(text: "Click checkout"), Clip(text: "Can you click on the checkout button"), Clip(text: "Open the blue mug for me please"),
        Clip(text: "Find some running shoes under fifty dollars"), Clip(text: "Send it to"),
        Clip(text: "Tell me what this page says [[slnc 300]] about shipping"), Clip(text: "Stop")
    ]
    private static let modelMs = 500.0

    private static let page = PageSnapshot(
        tabID: 1, docID: "d1", url: "https://shop.example/", title: "Example shop",
        elements: [PageElement(id: "e1", role: "button", name: "Checkout"), PageElement(id: "e2", role: "link", name: "Blue mug"), PageElement(id: "e3", role: "searchbox", name: "Search")])

    private static func run() async throws {
        let model = LocalVoiceModelOption.defaultModel
        if !model.isInstalled { try await VoiceModelDownloader.download(model) { _ in } }
        let voice = CohereSTTProvider()
        await voice.setModel(model)
        let runsOn = try await voice.prepare()
        _ = try await voice.transcribe(samples: [Float](repeating: 0, count: 16_000), languageHint: nil)
        print("      \(model.shortName) on \(runsOn). Milliseconds since the last sound. A quick model's first step is taken as \(Int(modelMs)) ms.")
        print("      end noticed | words ready | wait over, before -> now | first step, before -> now | heard")
        var before: [Double] = [], now: [Double] = []
        for clip in clips {
            guard let row = try await replay(clip, voice) else {
                print("      nothing was heard of \"\(clip.text)\"")
                continue
            }
            print("      " + row.line)
            // "Send it to" waits on purpose, and "stop" is noticed on another way.
            if !["Send it to", "Stop"].contains(clip.text) {
                before.append(row.before)
                now.append(row.now)
            }
        }
        print("      Middle, last sound to first step: \(middle(before)) ms before, \(middle(now)) ms now, over \(now.count) sentences")
        await voice.close()
        try expect(now.count >= 6, "too few sentences were heard to say anything")
        try expect(zip(before, now).allSatisfy { $1 <= $0 + 1 }, "something got slower")
    }

    /// Two voices of the Mac: one in a video, one of a person who talks over it. In a made-up room, through the app's own detector
    /// and voice model, with and without taking out what the Mac plays.
    private static func video() async throws {
        let model = LocalVoiceModelOption.defaultModel
        if !model.isInstalled { try await VoiceModelDownloader.download(model) { _ in } }
        let voice = CohereSTTProvider()
        await voice.setModel(model)
        _ = try await voice.prepare()
        let playing = try say("Welcome back to the channel. Open your settings and click on privacy. [[slnc 700]] Now search for the best headphones. [[slnc 700]] Close this tab, "
            + "and go to the next page. [[slnc 700]] Scroll down until you see the blue button. [[slnc 700]] Delete the last file, and open your email. [[slnc 700]] Play the next video, and turn the volume up.", voice: "Daniel")
        let echo = MadeUpRoom.echo(of: playing)
        var dice = MadeUpRoom.Dice(state: 21)
        let video = echo.map { $0 + dice.next() * 0.0005 }

        func words(_ sound: [Float]) async throws -> [String] {
            var detector = SpeechVADEngine(), found: [String] = []
            for start in stride(from: 0, through: sound.count - 160, by: 160) {
                for event in detector.processFrame(sound[start..<(start + 160)], timestampMs: Double(start) / 16).events {
                    if case .utteranceCompleted(let samples, _) = event { found.append(try await voice.transcribe(samples: samples, languageHint: "en").text) }
                }
            }
            return found.filter { !TurnTaking.words($0).isEmpty }
        }
        let silence = [Float](repeating: 0, count: 16_000)
        let raw = try await words(video + silence), clean = try await words(MadeUpRoom.clean(video, playing: playing) + silence)
        print("      The video alone. Before: \(raw.count) sentences, \(raw.joined(separator: " ").count) letters. Now: \(clean.count), \(clean)")

        var right = (0, 0)
        let asked = ["Scroll down", "Open the blue mug for me please", "Stop", "Can you click on the checkout button", "Close the first tab", "Find some running shoes under fifty dollars"]
        for text in asked {
            let said = try say(text, voice: "Samantha")
            var both = Array(video.prefix(5 * 16_000 + said.count + 16_000))
            // As loud as the video at the microphone.
            let much = pow(10, (MadeUpRoom.power(video[...]) - MadeUpRoom.power(said[...])) / 20)
            for i in said.indices where 5 * 16_000 + i < both.count { both[5 * 16_000 + i] += said[i] * much }
            let before = try await words(both + silence), after = try await words(MadeUpRoom.clean(both, playing: Array(playing.prefix(both.count))) + silence)
            if before.map(bare) == [bare(text)] { right.0 += 1 }
            if after.map(bare) == [bare(text)] { right.1 += 1 }
            print("      \"\(text)\" over it. Before: \(before). Now: \(after)")
        }
        print("      Heard right and nothing else: \(right.0) of \(asked.count) before, \(right.1) of \(asked.count) now")
        await voice.close()
        try expect(clean.count * 4 <= raw.count, "the video still gives requests")
        try expect(right.1 >= right.0 && right.1 * 2 >= asked.count, "the owner isn't heard over a video")
    }

    /// Whether the voice model writes the wake word so that it is recognized, and what a sentence that isn't for it costs.
    private static func wake() async throws {
        let model = LocalVoiceModelOption.defaultModel
        if !model.isInstalled { try await VoiceModelDownloader.download(model) { _ in } }
        let voice = CohereSTTProvider(), word = WakeWord()
        await voice.setModel(model)
        _ = try await voice.prepare()
        _ = try await voice.transcribe(samples: [Float](repeating: 0, count: 16_000), languageHint: nil)
        let called = ["Sky, open the blue mug for me please", "Hey Sky, scroll down", "Skybreak, stop", "Sky", "Skybreak", "Sky, what does this page say about shipping"]
        let others = ["Sky News at ten, with the weather for tomorrow", "The sky is clear tonight", "Did you feed the cat", "Sky blue is my favorite color", "Open the door for me, honey",
                      "Now search for the best headphones and close this tab"]
        var hits: [String: Int] = [:], total = 0, wrong: [String] = [], times: [Double] = [], seconds = 0.0
        for name in ["Samantha", "Daniel", "Karen", "Moira", "Rishi", "Tessa"] {
            for text in called + others {
                let sound = try say(text, voice: name)
                guard !sound.isEmpty else { continue }
                let from = MonotonicClock.nowMs()
                let heard = try await voice.transcribe(samples: sound, languageHint: "en").text
                times.append(MonotonicClock.nowMs() - from)
                seconds += Double(sound.count) / 16_000
                let rest = word.rest(of: heard, whole: true, asleep: true)
                if called.contains(text) {
                    total += 1
                    if rest != nil { hits[text, default: 0] += 1 } else { print("      \(name), \"\(text)\": not recognized in \"\(heard)\"") }
                } else if rest != nil { wrong.append("\(name): \(heard)") }
            }
        }
        await voice.close()
        let all = hits.values.reduce(0, +)
        for text in called { print("      \(hits[text] ?? 0) times: \"\(text)\"") }
        print("      Woke \(all) of \(total) times. Woke for nothing: \(wrong)")
        print("      Reading a sentence takes \(middle(times)) ms, \(String(format: "%.1f", times.reduce(0, +) / seconds / 10))% of the time somebody talks. Nothing while it is quiet")
        try expect(total >= 12 && all * 10 >= total * 8, "it doesn't wake often enough")
        try expect(wrong.isEmpty, "it wakes for others")
    }

    private static func bare(_ text: String) -> String { TurnTaking.words(text).joined(separator: " ") }

    /// 8 short sentences in 8 voices of the Mac. Said once, for all voice models.
    private static let shortClips: [(voice: String, text: String, samples: [Float])] = {
        let texts = ["Open mail", "No, the other one", "Go to the next one", "Play some music", "Can you open that for me", "Send it", "Mute this tab", "Is it done"]
        return ["Samantha", "Daniel", "Karen", "Moira", "Rishi", "Tessa", "Mónica", "Paulina"].flatMap { name in
            texts.compactMap { text in
                guard let samples = try? say(text, voice: name), !samples.isEmpty else { return nil }
                return (voice: name, text: text, samples: samples)
            }
        }
    }()

    /// The same sentences for every voice model, the way the app asks: English named, when the model can be told.
    static func compare(_ model: LocalVoiceModelOption, with voice: CohereSTTProvider) async throws {
        let hint = Spoken.hint(speaking: ["en"], modelKnows: model.supportedLanguages)
        var right = 0, times: [Double] = [], wrong: [String] = []
        for (name, text, samples) in shortClips {
            let heard = try await voice.transcribe(samples: samples, languageHint: hint)
            times.append(heard.latencyMs)
            if bare(heard.text) == bare(text) { right += 1 } else { wrong.append("\(name) \"\(text)\" -> \"\(heard.text)\"") }
        }
        print("      \(model.shortName): \(right) of \(shortClips.count) word for word, \(middle(times)) ms in the middle, \(Int(times.max() ?? 0)) ms at most")
        for line in wrong { print("        \(line)") }
    }

    /// Short sentences in several made-up voices, with the language left open and with English named.
    private static func short() async throws {
        let voice = CohereSTTProvider()
        await voice.setModel(.defaultModel)
        _ = try await voice.prepare()
        var open = 0, named = 0, all = 0
        for (name, text, samples) in shortClips {
            all += 1
            let guessed = try await voice.transcribe(samples: samples, languageHint: nil).text
            let told = try await voice.transcribe(samples: samples, languageHint: "en").text
            if bare(guessed) == bare(text) { open += 1 }
            if bare(told) == bare(text) { named += 1 }
            if bare(guessed) != bare(told) { print("      \(name), \"\(text)\": open \"\(guessed)\", English named \"\(told)\"") }
        }
        print("      Heard word for word: \(open) of \(all) with the language open, \(named) of \(all) with English named")
        await voice.close()
        try expect(all >= 16, "too few voices on this Mac")
        try expect(named >= open, "naming the language made it worse")
    }

    private static func middle(_ all: [Double]) -> Int { all.isEmpty ? 0 : Int(all.sorted()[all.count / 2]) }

    private static func replay(_ clip: Clip, _ voice: CohereSTTProvider) async throws -> (line: String, before: Double, now: Double)? {
        // Always the same quiet room.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func room(_ count: Int) -> [Float] {
            (0..<count).map { _ in
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.002
            }
        }
        let spoken = try say(clip.text)
        let audio = room(12_800) + zip(spoken, room(spoken.count)).map { $0 + $1 } + room(24_000)

        var detector = SpeechVADEngine()
        var at = 0.0
        /// Asked at the first pause, and when its words were there.
        var early: (samples: [Float], readyAt: Double, text: String)?
        var stoppedAt: Double?
        var pieces: [String] = []
        /// The recognizer does one thing at a time.
        var free = 0.0
        var result: (line: String, before: Double, now: Double)?

        func hear(_ samples: [Float]) async throws -> (text: String, readyAt: Double) {
            let start = MonotonicClock.nowMs()
            let text = try await voice.transcribe(samples: samples, languageHint: nil).text
            free = max(at, free) + MonotonicClock.nowMs() - start
            return (text, free)
        }

        var offset = 0
        while offset + SpeechVADEngine.frameSamples <= audio.count {
            at += SpeechVADEngine.frameDurationMs
            let (_, events) = detector.processFrame(audio[offset..<(offset + SpeechVADEngine.frameSamples)], timestampMs: at)
            offset += SpeechVADEngine.frameSamples
            for event in events {
                switch event {
                case .speechStarted: break
                case .previewReady(let samples):
                    // Like the app: never two at once.
                    guard free <= at else { continue }
                    let (text, ready) = try await hear(samples)
                    if stoppedAt == nil, Spoken.stopsEarly(text, paused: false) { stoppedAt = ready }
                case .endpointCandidate(let samples):
                    let (text, ready) = try await hear(samples)
                    early = (samples, ready, text)
                    if stoppedAt == nil, Spoken.stopsEarly(text, paused: true) { stoppedAt = ready }
                case .endpointCandidateRevoked: early = nil
                case .utteranceCompleted(let samples, let voiceEnd):
                    var text = "", ready = 0.0, askedAt: Double?
                    if let early, early.samples == samples {
                        (text, ready) = (early.text, max(at, early.readyAt))
                        askedAt = early.readyAt
                    } else {
                        (text, ready) = try await hear(samples)
                    }
                    early = nil
                    pieces.append(text)
                    let words = pieces.dropFirst().reduce(pieces[0]) { TurnTaking.join($0, $1) }
                    let wait = Double(Patience.normal.extraWaitMs(after: words))
                    let was = ready + wait
                    let over = ready + (SentenceEnd.isWhole(words, on: page) ? 0 : wait)
                    // Whole sentences have their question asked at the first pause.
                    let asked = Patience.quick.extraWaitMs(after: words) == 0 ? askedAt ?? over : over
                    let stepWas = clip.exact ? was : was + modelMs, stepNow = clip.exact ? over : max(over, asked + modelMs)
                    func since(_ time: Double) -> String { String(Int(time - voiceEnd)) }
                    var line = "\(since(at)) | \(since(ready)) | \(since(was)) -> \(since(over)) | \(since(stepWas)) -> \(since(stepNow)) | \"\(words)\""
                    if let stoppedAt { line += ", stopped a task at \(since(stoppedAt)), was \(since(ready))" }
                    result = (line, stepWas - voiceEnd, stepNow - voiceEnd)
                }
            }
        }
        return result
    }

    private static func say(_ text: String, voice: String? = nil) throws -> [Float] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-hearing-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = (voice.map { ["-v", $0] } ?? []) + ["-o", file.path, "--data-format=LEF32@16000", "--file-format=WAVE", text]
        try say.run()
        say.waitUntilExit()
        try expectEqual(say.terminationStatus, 0, "The Mac could not say the sentence")
        let sound = try AVAudioFile(forReading: file)
        guard sound.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: sound.processingFormat, frameCapacity: AVAudioFrameCount(sound.length)) else { return [] }
        try sound.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}
