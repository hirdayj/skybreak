import AppKit
import ApplicationServices
import Foundation
import AVFoundation
import CloudglideCore
import CloudglideMacOS
import CloudglideProviders
import CloudglideUI

var islandInMotion: [(String, () async throws -> Void)] {
    [("The island: the line to type on opens without a jerk", { try await IslandPictures.opensSmoothly(try await testApp()) })]
}

/// From every state to every other one, which takes a minute and a half. On GitHub: [island] in the commit message.
var everyWay: [(String, () async throws -> Void)] {
    [("The island: from each state to each other one in one movement", { try await IslandPictures.changesSmoothly(try await testApp()) })]
}

var islandTests: [(String, () async throws -> Void)] {
    islandInMotion + [
        ("The island: the drawings on the graphics chip compile", { try await IslandChecks.drawings() }),
        ("The island: the right one for every moment", { try await IslandChecks.everyMoment(try await testApp()) }),
        ("The island: lit from inside while it doesn't ask, and nothing leaves the pill", { try await IslandChecks.glow() }),
        ("The menu has only what is needed now", { try await IslandChecks.menu(try await testApp()) }),
        ("The island: what was asked for is kept when the owner uses the Mac", { try await IslandChecks.kept(try await testApp()) }),
        ("The island: the button for the microphone is a stop while it listens", { try await IslandChecks.click(try await testApp()) }),
        ("The island: steps come and go with a request", { try await IslandChecks.steps() }),
        ("The island: an answer stays until it is read", { try await IslandChecks.answers() }),
        ("VoiceOver is told when it asks, answers, is done or fails", { try await IslandChecks.announces(try await testApp()) }),
        ("A new company is asked about before anything goes there", { try await IslandChecks.companies(try await testApp()) }),
        ("A quick model that failed the safety test is never used by itself", { try await IslandChecks.riskyModels(try await testApp()) }),
        ("History is by day, the newest first", { try await IslandChecks.history() }),
        ("The shortcuts can be changed", { try await IslandChecks.shortcuts() }),
        ("A drawing moves with its window", { try await IslandChecks.drawingsMove() }),
        ("A long answer stays until it is closed", { try await IslandChecks.longAnswers(try await testApp()) }),
        ("The windows: clicks of the agent go through them, and setup ends with a request that worked", { try await IslandChecks.windows(try await testApp()) }),
        ("The particles around the island can be switched off", { try await IslandChecks.particles(try await testApp()) }),
        ("Memory is one list, and forgetting it all leaves nothing", { try await IslandChecks.memories(try await testApp()) }),
        ("The island: its words and particles stay with it", { try await IslandChecks.staysTogether(try await testApp()) }),
        ("The island says what it heard, looks at and finished", { try await IslandChecks.says(try await testApp()) }),
        ("Setup says hello, then one thing at a time", { try await IslandChecks.setup(try await testApp()) }),
        ("Opening the app never reads a saved key", testKeysAreOnlyLookedAt),
        ("A helper that quit doesn't take the app with it", testBrokenPipe),
        ("A microphone that changes underneath is still heard", testMicrophoneChanges)
    ]
}

/// Only when SKYBREAK_PICTURES names a folder. On GitHub: [pictures] in the commit message.
var islandPictures: [(String, () async throws -> Void)] {
    [
        ("Pictures of the island", {
            let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SKYBREAK_PICTURES"] ?? "")
            try await IslandPictures.take(try await testApp(), into: folder)
        })
    ]
}

@MainActor private func testApp() throws -> CloudglideViewModel {
    let app = CloudglideViewModel(memoryStore: try MemoryStore(databasePath: ":memory:"), initialProvider: ClaudeSubscriptionProvider(model: "haiku"))
    app.showingWelcome = false
    app.isExpanded = false
    return app
}

/// See `IslandClicks`.
@MainActor func runIsland() {
    guard let app = try? testApp() else { return print("no app") }
    IslandClicks.run(app)
}

/// See `QuitsWithWindowsOpen`.
@MainActor func runQuit() {
    guard let app = try? testApp() else { return print("no app") }
    QuitsWithWindowsOpen.run(app)
}

func testQuitting() async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("quit-" + UUID().uuidString)
    FileManager.default.createFile(atPath: log.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: log) }
    let process = Process()
    process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [QuitsWithWindowsOpen.argument]
    process.standardOutput = try FileHandle(forWritingTo: log)
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    for _ in 0..<200 where process.isRunning { try await Task.sleep(for: .milliseconds(100)) }
    let numbers = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    try expect(!process.isRunning, "it doesn't quit: \(numbers)")
    try expect(process.terminationReason == .exit && process.terminationStatus == 0, "quitting is a crash: \(process.terminationStatus), \(numbers)")
    try expect(numbers.count >= 2, "Settings was never closed: \(numbers)")
    print("   the island's number when Settings opened and when it closed: \(numbers)")
}

/// The island in a program of its own, looked at from outside with `ps`: 14 seconds of doing nothing, and 14 of showing a step.
func testLightAndQuiet() async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("rest-" + UUID().uuidString)
    FileManager.default.createFile(atPath: log.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: log) }
    let process = Process()
    process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [IslandClicks.argument]
    process.environment = ProcessInfo.processInfo.environment.merging(["SKYBREAK_CLICK_INSIDE": "rest"]) { $1 }
    process.standardOutput = try FileHandle(forWritingTo: log)
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { process.terminate() }
    /// Seconds of processor time so far, and megabytes in memory.
    func used() async throws -> (seconds: Double, megabytes: Double) {
        let said = try await CancellableProcess.run(executablePath: "/bin/ps", arguments: ["-o", "cputime=,rss=", "-p", String(process.processIdentifier)], timeoutSeconds: 5)
        let words = said.stdout.split(separator: " ").map(String.init)
        guard words.count == 2, let kilobytes = Double(words[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { throw TestFailure(message: "ps said \(said.stdout)") }
        return (words[0].split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }, kilobytes / 1_024)
    }
    func measure(_ sign: String) async throws -> (percent: Double, megabytes: Double) {
        for _ in 0..<250 where !((try? String(contentsOf: log, encoding: .utf8)) ?? "").contains(sign) { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(3))
        let start = MonotonicClock.nowMs(), before = try await used()
        try await Task.sleep(for: .seconds(14))
        let after = try await used()
        return ((after.seconds - before.seconds) / (MonotonicClock.nowMs() - start) * 100_000, after.megabytes)
    }
    let rest = try await measure("resting"), work = try await measure("working"), plain = try await measure("plain")
    print(String(format: "  The island takes %.1f%% of one processor core at rest, %.1f%% while a step is shown and %.1f%% at rest without particles, and %.0f then %.0f MB", rest.percent, work.percent, plain.percent, rest.megabytes, work.megabytes))
    // It was 15.5 and 33.7 on the same Mac until build 202.
    try expect(rest.percent < 10 && work.percent < 25, "it takes too much")
}

/// The app in front stays in front when the line opens, so whether the keys still go into it has to be seen. macOS is asked whose they are, and
/// a letter is handed to the window. It isn't pressed: on macOS 27.3 a program that a test started gets no made-up key, in no window.
func testIslandKeys() async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("keys-" + UUID().uuidString)
    FileManager.default.createFile(atPath: log.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: log) }
    let process = Process()
    process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [IslandClicks.argument]
    process.environment = ProcessInfo.processInfo.environment.merging(["SKYBREAK_CLICK_INSIDE": "keys"]) { $1 }
    process.standardOutput = try FileHandle(forWritingTo: log)
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { process.terminate() }
    func lines() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    /// The program that macOS gives the keys to.
    func hasKeys() -> String {
        var out: CFTypeRef?, pid: pid_t = 0
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &out) == .success, let out, CFGetTypeID(out) == AXUIElementGetTypeID() else { return "nobody says" }
        AXUIElementGetPid(out as! AXUIElement, &pid)
        return pid == process.processIdentifier ? "the island" : NSRunningApplication(processIdentifier: pid)?.localizedName ?? "another"
    }
    var owners: [String] = []
    for _ in 0..<600 where lines().last != "end" {
        if lines().filter({ $0 == "open" || $0 == "closed" }).count > owners.count { owners.append(hasKeys()) }
        try await Task.sleep(for: .milliseconds(30))
    }
    let said = lines()
    print("   the keys belong to: " + owners.joined(separator: ", ") + ". It says: " + said.joined(separator: ", "))
    if said.contains(where: { $0.hasPrefix("nobody") }) { return }
    try expect(owners.count == 4 && owners[0] == "the island" && owners[2] == "the island" && owners[1] != "the island" && owners[3] != "the island", "the keys belong to \(owners)")
    try expectEqual(said, ["open", "typed x", "closed", "open", "typed x", "closed", "end"])
}

/// Clicked in two ways: handed to the window, which works behind a locked screen too, and from another program.
func testIslandClicks() async throws {
    let empty = FileManager.default.temporaryDirectory.appendingPathComponent("no-voice-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: empty) }
    func start(inside: Bool) throws -> (process: Process, lines: () -> [String]) {
        let log = empty.appendingPathComponent("log-\(inside)")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let process = Process()
        process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [IslandClicks.argument]
        process.environment = ProcessInfo.processInfo.environment.merging(["CLOUDGLIDE_MODELS_DIR": empty.path, "SKYBREAK_CLICK_INSIDE": inside ? "1" : "0"]) { $1 }
        process.standardOutput = try FileHandle(forWritingTo: log)
        process.standardError = FileHandle.nullDevice
        try process.run()
        return (process, { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) })
    }
    let quiet = try start(inside: true)
    defer { quiet.process.terminate() }
    for _ in 0..<200 where quiet.lines().last != "end" { try await Task.sleep(for: .milliseconds(100)) }
    let said = quiet.lines()
    for click in IslandClicks.clicks {
        guard let at = said.firstIndex(of: "> " + click.name) else { throw TestFailure(message: "never got to \(click.name): \(said)") }
        try expectEqual(said[(at + 1)...].prefix { !$0.hasPrefix(">") && $0 != "end" }.joined(separator: " "), click.does, click.name)
    }

    // Its island is in the same place.
    quiet.process.terminate()
    // Not `waitUntilExit`: that waits on the thread that started it, and after an `await` this is another one.
    for _ in 0..<60 where quiet.process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    if quiet.process.isRunning { kill(quiet.process.processIdentifier, SIGKILL) }
    guard AXIsProcessTrusted() else { return print("   not checked from outside: this Mac doesn't let the tests use Accessibility") }
    let (process, lines) = try start(inside: false)
    defer { process.terminate() }
    for _ in 0..<60 where lines().last != "there" { try await Task.sleep(for: .milliseconds(100)) }
    guard let place = lines().first(where: { $0.hasPrefix("place") })?.split(separator: " ").compactMap({ Double($0) }), place.count == 4 else { throw TestFailure(message: "no island: \(lines()). \(screenState())") }
    try expect(lines().contains("a click goes to the island"), "something lies over the island: \(lines()). \(screenState())")
    guard let other = lines().first(where: { $0.hasPrefix("ordinary") })?.split(separator: " ").compactMap({ Double($0) }), other.count == 4 else { throw TestFailure(message: "nothing to compare with: \(lines())") }
    /// With the pointer, or put into the program's own queue with the window on it.
    func post(_ type: CGEventType, _ at: CGPoint, window: Double, pointer: Bool) {
        guard let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: at, mouseButton: .left) else { return }
        if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        if pointer { return event.post(tap: .cghidEventTap) }
        for field in [CGEventField(rawValue: 51), .mouseEventWindowUnderMousePointer, .mouseEventWindowUnderMousePointerThatCanHandleThisEvent] {
            if let field { event.setIntegerValueField(field, value: Int64(window)) }
        }
        event.postToPid(process.processIdentifier)
    }
    /// What the program did, without the lines about what arrived.
    func click(_ spot: CGPoint, window: Double, hold: Int, again: Int? = nil, pointer: Bool) async throws -> [String] {
        if pointer {
            post(.mouseMoved, CGPoint(x: spot.x, y: spot.y + 3), window: window, pointer: true)
            post(.mouseMoved, spot, window: window, pointer: true)
            try await Task.sleep(for: .milliseconds(200))
        }
        let before = lines().count
        post(.leftMouseDown, spot, window: window, pointer: pointer)
        try await Task.sleep(for: .milliseconds(hold))
        // A hand is never quite still.
        post(.leftMouseDragged, CGPoint(x: spot.x + 1, y: spot.y), window: window, pointer: pointer)
        post(.leftMouseUp, CGPoint(x: spot.x + 1, y: spot.y), window: window, pointer: pointer)
        if let again {
            try await Task.sleep(for: .milliseconds(again))
            post(.leftMouseDown, spot, window: window, pointer: pointer)
            try await Task.sleep(for: .milliseconds(hold))
            post(.leftMouseUp, spot, window: window, pointer: pointer)
        }
        try await Task.sleep(for: .milliseconds(900))
        return Array(lines().dropFirst(before))
    }
    // On macOS 27.3 no window of a program that a test started hears a click the test makes. macOS says nothing about it.
    // So an ordinary window is clicked first. If that one hears it, the island has to as well. If not, this can't tell anything about the island.
    var heard: Bool?
    for pointer in [true, false] where heard == nil {
        if try await click(CGPoint(x: other[0], y: other[1]), window: other[3], hold: 100, pointer: pointer).contains(where: { $0.hasPrefix("# down") && $0.hasSuffix("NSWindow") }) { heard = pointer }
    }
    guard let heard else { return print("   not checked from outside: this macOS gives an ordinary window of the same program no made-up click either") }
    var wrong: [String] = []
    for one in IslandClicks.clicks {
        let did = try await click(CGPoint(x: place[0] + (one.beside ? place[2] : 0), y: place[1]), window: place[3], hold: one.hold, again: one.again, pointer: heard).filter { !$0.hasPrefix("#") }.joined(separator: " ")
        if did != one.does { wrong.append("\(one.name): \(did.isEmpty ? "nothing" : did), not \(one.does.isEmpty ? "nothing" : one.does)") }
    }
    print("   clicked from outside, \(heard ? "with the pointer" : "handed over")")
    try expect(wrong.isEmpty, "clicked from outside, \(wrong.joined(separator: "; ")). What arrived: \(lines().joined(separator: ", ")). \(screenState())")
}

/// Reading a key makes macOS ask for the Mac's password after an update. Looking whether it is there must not.
private func testKeysAreOnlyLookedAt() async throws {
    let asked = APIKeyKeychainStore.timesAsked
    let app = try await testApp()
    await app.refreshDiagnostics()
    try expectEqual(APIKeyKeychainStore.timesAsked, asked, "a key was read without being needed")
    // Saved by another program, so reading it would ask.
    let place = "test-" + UUID().uuidString
    func security(_ arguments: [String]) throws {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        tool.arguments = arguments + ["-a", place, "-s", "app.skybreak.api-keys"]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        try tool.run()
        tool.waitUntilExit()
    }
    try expect(!APIKeyKeychainStore.isThere(account: place))
    try security(["add-generic-password", "-w", "made-up"])
    defer { try? security(["delete-generic-password"]) }
    try expect(APIKeyKeychainStore.isThere(account: place), "a saved key isn't seen")
}

/// Without this the whole test program ends here, just like the app did.
private func testBrokenPipe() async throws {
    BrokenPipe.survive()
    let pipe = Pipe()
    try pipe.fileHandleForReading.close()
    do { try pipe.fileHandleForWriting.write(contentsOf: Data("hello".utf8)) } catch { return }
    throw TestFailure(message: "writing to a closed pipe worked")
}

/// AirPods that connect give another format in the middle of it.
private func testMicrophoneChanges() async throws {
    func format(_ rate: Double, _ channels: AVAudioChannelCount) throws -> AVAudioFormat {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false) else { throw TestFailure(message: "no format") }
        return format
    }
    guard let converter = TapConverter(from: try format(48_000, 1), to: try format(16_000, 1)) else { throw TestFailure(message: "no converter") }
    for (rate, channels) in [(48_000.0, 1), (24_000, 1), (16_000, 1), (44_100, 2)] as [(Double, AVAudioChannelCount)] {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: try format(rate, channels), frameCapacity: 4_096) else { throw TestFailure(message: "no buffer") }
        buffer.frameLength = 4_096
        for channel in 0..<Int(channels) { for i in 0..<4_096 { buffer.floatChannelData?[channel][i] = 0.5 } }
        var count = 0, loudest: Float = 0
        for _ in 0..<4 {
            let samples = converter.samples(of: buffer) ?? []
            count += samples.count
            loudest = max(loudest, samples.max() ?? 0)
        }
        let wanted = 4 * 4_096 * 16_000 / rate
        try expect(abs(Double(count) - wanted) < wanted * 0.1, "\(count) samples instead of \(wanted) at \(rate)")
        try expect(loudest > 0.4, "nothing heard at \(rate)")
    }
}
