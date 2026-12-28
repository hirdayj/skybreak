import Foundation

/// A test that never ends is named, and the run stops. On GitHub's Mac every minute costs money.
final class HangClock: @unchecked Sendable {
    private let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tests.hang"))

    init(_ name: String, seconds: Double = 45) {
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler {
            print("  [FAIL] \(name): still not done after \(Int(seconds)) s, so the run stops here")
            print(whatItDoes(lines: 220))
            fflush(stdout)
            _exit(1)
        }
        timer.resume()
    }

    func stop() { timer.cancel() }
}

/// What every thread of this program is doing. Empty when that can't be seen.
func whatItDoes(lines most: Int) -> String {
    let sample = Process(), out = Pipe()
    sample.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    sample.arguments = ["\(getpid())", "1", "-mayDie"]
    sample.standardOutput = out
    sample.standardError = FileHandle.nullDevice
    guard (try? sample.run()) != nil else { return "" }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let lines = text.components(separatedBy: "Call graph:").last?.split(separator: "\n").prefix(most) ?? []
    return lines.map { "    | " + $0.trimmingCharacters(in: .whitespaces).prefix(170) }.joined(separator: "\n")
}

/// Says what the main thread was doing when it stood still for more than two seconds. A frozen screen is a bug, also when the test passes.
final class FreezeWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var answered = Date()
    private var told = 0

    func start() {
        Thread.detachNewThread { [self] in
            while true {
                DispatchQueue.main.async { [self] in lock.withLock { answered = Date() } }
                Thread.sleep(forTimeInterval: 0.5)
                guard Date().timeIntervalSince(lock.withLock { answered }) > 2, told < 2 else { continue }
                told += 1
                print("  The main thread stands still:")
                print(whatItDoes(lines: 60))
                Thread.sleep(forTimeInterval: 5)
            }
        }
    }
}
