import Foundation
import SkybreakBrowser

/// When the island stands still for a few seconds, this writes down what the program was doing, for "Copy report". Only names of functions,
/// and only of the thread that draws: no words, no pages, no paths. It is written to a file, because a frozen app is usually ended.
package final class FreezeReport: @unchecked Sendable {
    private let file: URL
    private let after: Double
    private let queue = DispatchQueue(label: "app.skybreak.freeze", qos: .utility)
    private var timer: (any DispatchSourceTimer)?
    /// Since when the main thread owes an answer. In time that stands still while the Mac sleeps.
    private var asked: Double?
    /// One freeze is written down once.
    private var told = false

    package init(file: URL = BrowserInstaller.applicationSupport.appendingPathComponent("Skybreak/freeze.txt"), after: Double = 4) {
        self.file = file
        self.after = after
    }

    package func start(every: Double = 2) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(Int(every * 200)))
        timer.setEventHandler { [weak self] in self?.look() }
        queue.async { [self] in
            self.timer = timer
            timer.resume()
        }
    }

    package func stop() { queue.async { [self] in timer?.cancel(); timer = nil } }

    private func look() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let asked else {
            asked = now
            DispatchQueue.main.async { [weak self] in
                self?.queue.async { [weak self] in
                    self?.asked = nil
                    self?.told = false
                }
            }
            return
        }
        guard now - asked >= after, !told else { return }
        told = true
        let doing = Self.mainThread(in: Self.sample())
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let words = (["Stood still for more than \(Int(now - asked)) s, \(Date().formatted(.iso8601)), build \(build):"] + (doing.isEmpty ? ["  macOS didn't say in what"] : doing.map { "  " + $0 })).joined(separator: "\n")
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(words.utf8).write(to: file, options: .atomic)
    }

    package func newest(days: Double = 14) -> String? {
        guard let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(date) < days * 86_400 else { return nil }
        return try? String(contentsOf: file, encoding: .utf8)
    }

    /// Apple's own tool, on every Mac. It also sees what a stuck program does.
    private static func sample() -> String {
        // Without a name it leaves a file of its own behind, with paths in it.
        let all = FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: all) }
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        tool.arguments = ["\(getpid())", "1", "-mayDie", "-file", all.path]
        tool.standardOutput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        guard (try? tool.run()) != nil else { return "" }
        tool.waitUntilExit()
        return (try? Data(contentsOf: all)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The way down to where the main thread is, the last `most` steps of it: "AudioToolbox AudioUnitInitialize".
    package static func mainThread(in sample: String, most: Int = 24) -> [String] {
        guard let graph = sample.range(of: "Call graph:") else { return [] }
        var way: [String] = [], inside = false, depth = -1
        for line in sample[graph.upperBound...].split(separator: "\n") {
            if line.contains("Thread_") {
                if inside { break }
                inside = line.contains("main-thread")
                continue
            }
            guard inside, let digit = line.firstIndex(where: \.isNumber) else { continue }
            // It goes down one step at a time. The first line that doesn't is another branch, seen less often.
            let now = line.distance(from: line.startIndex, to: digit)
            guard now > depth else { break }
            depth = now
            guard let place = line.range(of: "  (in ") else { continue }
            let name = line[digit...].drop(while: \.isNumber)[..<place.lowerBound].trimmingCharacters(in: .whitespaces)
            let part = line[place.upperBound...].prefix { $0 != ")" }
            way.append("\(part) \(name.prefix(140))")
        }
        return Array(way.suffix(most))
    }
}
