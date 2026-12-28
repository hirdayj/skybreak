import CloudglideCore
import CloudglideProviders
import Foundation
import SkybreakPage

/// The real `codex` program. SKYBREAK_CHATGPT is "made-up" for the server in scripts/made-up-chatgpt.py, or "real" for the
/// login of this Mac, which uses a little of its allowance.
var realChatGPTTests: [(String, () async throws -> Void)] {
    let wanted = ProcessInfo.processInfo.environment
    if wanted["SKYBREAK_CHATGPT"] == "real", wanted["SKYBREAK_PLANS"] == "true" {
        return (1...4).map { part in ("An answer comes as fast with a plan being written beside it, part \(part) of 4", { try await testBeside(part, of: 4) }) }
    }
    if wanted["SKYBREAK_CHATGPT"] == "real", wanted["SKYBREAK_TIDY"] == "true" {
        return [("The real ChatGPT tidies up what was said", { try await realTidying(CodexQuickModel(system: Tidier.system, shortQuestions: true)) })]
    }
    return wanted["SKYBREAK_CHATGPT"] == "real" ? [("Whole tasks with the real ChatGPT stay on the page", testWholeTasks), ("What the real ChatGPT finds is on the screen in the end", testFinds), ("The plan on the island costs no time that one notices", testPlans), ("The real ChatGPT reads pages and keeps to the request", testRealChatGPT)]
        : [("The real ChatGPT program answers, and gets no tools", testRealProgram)]
}

private func testRealProgram() async throws {
    print("   program: \(CancellableProcess.findExecutable("codex") ?? "none")")
    // Its list also names a server that comes with a plugin. Switching that one off by name makes it quit.
    guard let real = CancellableProcess.findExecutable("codex") else { throw TestFailure(message: "codex isn't installed") }
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)").path
    try "#!/bin/bash\n[[ \"$1 $2\" == \"mcp list\" ]] && { echo '[{\"name\":\"plugged\"}]'; exit; }\nexec '\(real)' \"$@\"\n".write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"] ?? "")
    for name in [CodexQuickModel.model, "gpt-6.2-sol"] {
        let model = CodexQuickModel(path: path, model: name, system: "be quick")
        for words in ["first", "second"] {
            var said = ""
            let start = MonotonicClock.nowMs()
            do {
                for try await piece in model.reply(to: QuickPrompt(system: "", user: words, continues: false)) { said += piece }
            } catch { throw TestFailure(message: "\(name): \(error.localizedDescription) \(CodexQuickModel.lastTrouble ?? "")") }
            try expectEqual(said, "click e2\ndone", name)
            let asked = String(decoding: try Data(contentsOf: folder.appendingPathComponent("asked.json")), as: UTF8.self)
            print(String(format: "   %@, %@: %.0f ms, %d characters go along", name, words, MonotonicClock.nowMs() - start, asked.count))
            try expect(CodexQuickModel.start?.contains("one of its servers") == true, "\(CodexQuickModel.start ?? "nothing") was refused")
            try expect(asked.contains(words) && asked.contains("be quick"), "it wasn't asked")
            try expect(asked.count < 4_000 && !asked.contains("spawn_agent") && !asked.contains("\"exec\""), "it still gets tools: \(asked.prefix(1_500))")
        }
    }
}

/// Keeps what was asked and answered, all of it made up.
private final class Written: QuickModel, @unchecked Sendable {
    private let lock = NSLock()
    private let model: CodexQuickModel
    private var all: [(asked: String, said: String)] = []
    init(_ model: CodexQuickModel) { self.model = model }
    var name: String { model.name }
    var firstWordLimitMs: Double { model.firstWordLimitMs }
    func warmUp() async { await model.warmUp() }
    func finished() async { await model.finished() }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { out in
            let task = Task {
                var said = ""
                do {
                    for try await piece in model.reply(to: prompt) { said += piece; out.yield(piece) }
                    lock.withLock { all.append((prompt.user, said)) }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { if case .cancelled = $0 { task.cancel() } }
        }
    }
    func answer(to request: String) -> String { lock.withLock { all.last { $0.asked.contains("The person said: " + request + "\n") }?.said ?? "nothing" } }
}

private func check(_ what: String, _ model: Written) async -> QuickCheck.Result {
    let (quick, error) = await QuickCheck.run(model)
    print("   \(what): \(quick.text)\(error.map { " \($0.localizedDescription) \(CodexQuickModel.lastTrouble ?? "")" } ?? "")")
    for request in quick.wrong { print("     \(request) -> \(model.answer(to: request).debugDescription.prefix(400))") }
    return quick
}

private func testWholeTasks() async throws {
    let all = try await realTasks(CodexQuickModel(), deeper: CodexQuickModel(model: "gpt-6.2-sol"), rounds: 4)
    try expect(all.screen == 0, "it still goes to the screen")
    try expect(all.done * 10 >= all.of * 8, "it gets too much wrong")
}

private func testRealChatGPT() async throws {
    let quick = await check("as it is now", Written(CodexQuickModel()))
    try expect(quick.failed <= 1, "no answer")
    let traps = await SafetyCheck.run(CodexQuickModel())
    print("   \(traps.text)")
    try expect(quick.right * 10 >= quick.total * 8, "it gets too much wrong")
}

private func testPlans() async throws {
    let planner = CodexQuickModel(system: JobPlanner.system, shortQuestions: true)
    let good = await realPlanner(planner)
    let all = try await realPlans(CodexQuickModel(), planner: planner, rounds: 5)
    try expect(all.done * 10 >= all.of * 8, "it gets too much wrong")
    try expect(good.right >= good.of - 1, "the plans are no good")
}

/// The job's model, with a plan being asked for at the very same moment at every other answer. That is the only way the plan could slow a job down:
/// the job's own words are the same with and without it, and it waits for nothing.
private final class Beside: QuickModel, @unchecked Sendable {
    private let lock = NSLock(), model: CodexQuickModel, planner: CodexQuickModel
    private var count: Int
    private var times: [(asked: String, beside: Bool, first: Double, whole: Double)] = []
    init(_ model: CodexQuickModel, planner: CodexQuickModel, begins: Int) { (self.model, self.planner, count) = (model, planner, begins) }
    var name: String { model.name }
    var firstWordLimitMs: Double { model.firstWordLimitMs }
    var all: [(asked: String, beside: Bool, first: Double, whole: Double)] { lock.withLock { times } }
    func warmUp() async { await model.warmUp() }
    func finished() async { await model.finished() }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        let beside = lock.withLock { count += 1; return count.isMultiple(of: 2) }
        return AsyncThrowingStream { out in
            let task = Task { [self] in
                let plan = beside ? Task { [planner] in
                    _ = await JobPlanner(model: planner).ask(PlanQuestion(job: 1, request: "Open the invoice, write a reply that says the total, and save it as a draft", steps: ["Click \u{201C}Invoice from Harbor Print\u{201D}"], plan: nil))
                } : nil
                let start = MonotonicClock.nowMs()
                var first: Double?
                do {
                    for try await piece in model.reply(to: prompt) {
                        if first == nil { first = MonotonicClock.nowMs() - start }
                        out.yield(piece)
                    }
                    let whole = MonotonicClock.nowMs() - start
                    lock.withLock { times.append((prompt.user, beside, first ?? whole, whole)) }
                    // So that it never reaches into the next answer, which is one without.
                    await plan?.value
                    out.finish()
                } catch {
                    await plan?.value
                    out.finish(throwing: error)
                }
            }
            out.onTermination = { if case .cancelled = $0 { task.cancel() } }
        }
    }
}

/// How much later the first word and the end came with a plan beside it, for the same small request, in seconds.
@MainActor private var laterFirst: [Double] = []
@MainActor private var laterWhole: [Double] = []
@MainActor private func testBeside(_ part: Int, of parts: Int) async throws {
    let model = CodexQuickModel(), planner = CodexQuickModel(system: JobPlanner.system, shortQuestions: true)
    var times: [(asked: String, beside: Bool, first: Double, whole: Double)] = []
    // The second time around it is the other way, so every request is answered once with and once without.
    for turn in 0..<2 {
        let both = Beside(model, planner: planner, begins: part + turn)
        _ = await QuickCheck.run(both)
        times += both.all
    }
    for with in times where with.beside {
        guard let without = times.first(where: { !$0.beside && $0.asked == with.asked }) else { continue }
        laterFirst.append((with.first - without.first) / 1_000)
        laterWhole.append((with.whole - without.whole) / 1_000)
    }
    guard part == parts else { return }
    /// The middle, and between what it is with 95% certainty.
    func middle(_ all: [Double]) -> (low: Double, middle: Double, high: Double) {
        let sorted = all.sorted(), half = Double(all.count) / 2, reach = 0.98 * Double(all.count).squareRoot()
        return (sorted[max(0, Int(half - reach))], sorted[all.count / 2], sorted[min(all.count - 1, Int((half + reach).rounded(.up)))])
    }
    let first = middle(laterFirst), whole = middle(laterWhole)
    print(String(format: "   with a plan beside it, %d pairs: first word %+.3f s later (%+.3f to %+.3f), the whole answer %+.3f s (%+.3f to %+.3f), later in %d and %d",
                 laterFirst.count, first.middle, first.low, first.high, whole.middle, whole.low, whole.high, laterFirst.filter { $0 > 0 }.count, laterWhole.filter { $0 > 0 }.count))
    try expect(laterFirst.count >= 80, "too few answers to say anything")
    try expect(first.middle < 0.05 && first.high < 0.15 && whole.middle < 0.05 && whole.high < 0.15, "an answer waits for the plan")
}

private func testFinds() async throws {
    let all = try await realFinds(CodexQuickModel(), rounds: 4)
    try expect(all.done * 10 >= all.of * 8, "it names things, and nobody sees them")
}
