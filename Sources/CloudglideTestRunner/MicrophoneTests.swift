import CloudglideMacOS
import CloudglideUI
import Foundation

/// The microphone and the island stay apart: a sound device that doesn't answer stops nothing else.
var microphoneTests: [(String, () async throws -> Void)] {
    [
        ("A microphone that hangs doesn't stop the island", { try await testHangingMicrophone() }),
        ("A microphone that changes while it opens is opened again", { try await testChangingMicrophone() }),
        ("Standing still is written down, in names of functions", { try await testFreezeReport() })
    ]
}

/// Opens at once, or only after a while, and then says a little every 20 ms.
private final class MadeUpMicrophone: MicrophoneSource, @unchecked Sendable {
    private let hangs: Double, sounds: Bool, says: @Sendable (String) -> Void
    private let lock = NSLock()
    private var timer: (any DispatchSourceTimer)?
    private var onChange: (@Sendable () -> Void)?

    init(hangs: Double = 0, sounds: Bool = true, says: @escaping @Sendable (String) -> Void) { (self.hangs, self.sounds, self.says) = (hangs, sounds, says) }

    func open(device: String, sound: @escaping @Sendable ([Float]) -> Void, changed: @escaping @Sendable () -> Void) throws {
        if Thread.isMainThread { says("main") }
        if hangs > 0 { Thread.sleep(forTimeInterval: hangs) }
        says("open")
        lock.withLock { onChange = changed }
        guard sounds else { return }
        let timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now(), repeating: 0.02)
        timer.setEventHandler { sound([Float](repeating: 0.001, count: 320)) }
        timer.resume()
        lock.withLock { self.timer = timer }
    }

    func change() { lock.withLock { onChange }?() }
    var isRunning: Bool { lock.withLock { timer != nil } }
    func close() {
        says("close")
        lock.withLock { timer?.cancel(); timer = nil }
    }
}

private final class Notes: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
    func count(_ line: String) -> Int { all.filter { $0 == line }.count }
}

@MainActor private func waits(_ seconds: Double, until done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    return done()
}

@MainActor private func testHangingMicrophone() async throws {
    let notes = Notes(), first = Notes()
    let service = AudioCaptureService(openLimit: 0.4) {
        first.add("made")
        return MadeUpMicrophone(hangs: first.all.count == 1 ? 1.5 : 0) { notes.add($0) }
    }
    // Whether anything else still runs meanwhile: the longest pause between two looks at the clock.
    var longest = 0.0, last = Date(), over = false
    let clock = Task { @MainActor in
        while !over {
            try? await Task.sleep(for: .milliseconds(10))
            longest = max(longest, Date().timeIntervalSince(last))
            last = Date()
        }
    }
    defer { over = true; clock.cancel() }
    let start = Date()
    var failed = false, heard = 0
    do { try await service.start(callbacks: .init()) } catch { failed = true }
    let took = Date().timeIntervalSince(start)
    try expect(failed && took < 1, "it waited \(took) s for a microphone that hangs")
    // The next one works, while the first still hangs.
    try await service.start(callbacks: .init(onAudioLevel: { _ in heard += 1 }))
    try expect(await waits(1) { heard > 2 }, "nothing is heard from the second one")
    try expect(longest < 0.3, "the island stood still for \(longest) s")
    try expectEqual(notes.count("main"), 0, "opened on the thread that draws")
    // The one that hung opens after all. It is closed, and the good one goes on.
    try expect(await waits(2.5) { notes.count("close") >= 1 && notes.count("open") == 2 }, "the late one stayed open: \(notes.all)")
    let before = heard
    try expect(await waits(1) { heard > before + 2 }, "the good one stopped")
    // Switched off while it opens: nothing stays on, and whoever waited is told.
    let slow = Notes()
    let other = AudioCaptureService(openLimit: 3) { MadeUpMicrophone(hangs: 0.3) { slow.add($0) } }
    let opening = Task { @MainActor in do { try await other.start(callbacks: .init()); return "open" } catch is CancellationError { return "stopped" } catch { return "failed" } }
    try await Task.sleep(for: .milliseconds(80))
    other.stop()
    try expectEqual(await opening.value, "stopped")
    try expect(await waits(1) { slow.count("close") >= 1 }, "it stayed on: \(slow.all)")
    service.stop()
}

@MainActor private func testChangingMicrophone() async throws {
    let notes = Notes()
    let service = AudioCaptureService(openLimit: 2) { MadeUpMicrophone(hangs: 0.15) { notes.add($0) } }
    var heard = 0
    let opening = Task { @MainActor in try await service.start(callbacks: .init(onAudioLevel: { _ in heard += 1 })) }
    try await Task.sleep(for: .milliseconds(50))
    service.microphone = "another-one"
    try await opening.value
    try expect(await waits(2) { notes.count("open") == 2 }, "the one chosen meanwhile wasn't opened: \(notes.all)")
    let before = heard
    try expect(await waits(1) { heard > before + 2 }, "nothing is heard after the change")
    service.stop()
    try expect(await waits(1) { notes.count("close") >= 2 }, "one stayed on: \(notes.all)")
}

@inline(never) private func standsStillForTheTest(_ seconds: Double) { usleep(UInt32(seconds * 1_000_000)) }

@MainActor private func testFreezeReport() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("freeze-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let report = FreezeReport(file: folder.appendingPathComponent("freeze.txt"), after: 0.6)
    report.start(every: 0.2)
    try await Task.sleep(for: .milliseconds(1_000))
    try expectEqual(report.newest(), nil, "it said so without a freeze")
    standsStillForTheTest(3.5)
    // Apple's sample can take time to symbolize the stack after recording.
    // Keep the same freeze and assertions. Give it room on a busy Mac.
    let finishedPause = ProcessInfo.processInfo.systemUptime
    _ = await waits(20) { report.newest() != nil }
    print("   Freeze report delay after pause: \(Int((ProcessInfo.processInfo.systemUptime - finishedPause) * 1000)) ms")
    report.stop()
    guard let said = report.newest() else { throw TestFailure(message: "nothing was written down") }
    print("   " + said.split(separator: "\n").suffix(4).joined(separator: "\n   "))
    try expect(said.contains("testFreezeReport") && said.contains("usleep"), "it doesn't say where: \(said)")
    try expect(!said.contains("/Users/"), "a path is in it")
    let made = """
    Analysis of sampling Example
    Call graph:
        80 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
        + 80 start  (in dyld) + 6000  [0x1]
        +   80 main  (in Example) + 20  [0x2]
        +     80 AudioUnitInitialize  (in AudioToolbox) + 4  [0x3]
        +       79 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x4]
        +       1 other  (in Example) + 8  [0x5]
        80 Thread_2
          80 nothing  (in Example) + 1  [0x6]
    """
    try expectEqual(FreezeReport.mainThread(in: made), ["dyld start", "Example main", "AudioToolbox AudioUnitInitialize", "libsystem_kernel.dylib mach_msg2_trap"])
}
