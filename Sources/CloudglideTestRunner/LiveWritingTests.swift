import CloudglideCore
import CloudglideMacOS
import CloudglideUI
import Foundation
import SkybreakPage

var liveWritingTests: [(String, () async throws -> Void)] { [
    ("Writing along: what starts it, and what doesn't", testWritingStarts),
    ("Writing along: words arrive while they are said, and end up right", testWritingWords),
    ("Writing along: lists", testWritingLists),
    ("Writing along: in the app, with everything that ends it", testWritingInApp),
    ("Writing along: fillers never get there", testFillers),
    ("Writing along: what a model tidied up takes the place of what was said", testTidyWords),
    ("Writing along: tidied up in the app, while they go on talking", testTidyInApp)
] }

/// What stands there after some changes, as a field would have it.
private struct Paper {
    var text = ""
    var backs = 0
    mutating func take(_ edit: LiveWriting.Edit?) {
        guard let edit else { return }
        text = String(text.dropLast(edit.back)) + edit.add
        backs += edit.back
    }
}

/// Said word by word, each reading one word longer, and then the whole.
private func say(_ sentence: String, to writing: inout LiveWriting, on paper: inout Paper) -> [String] {
    let words = sentence.split(separator: " ")
    var seen: [String] = []
    for count in 1...max(1, words.count) {
        paper.take(writing.hear(words.prefix(count).joined(separator: " ")))
        seen.append(paper.text)
    }
    paper.take(writing.finish(sentence))
    return seen
}

private func testWritingStarts() throws {
    func body(_ text: String, whole: Bool = false) -> String? { LiveWriting.start(text, whole: whole).map { "\($0.look): \($0.body)" } }
    for (said, wanted) in [
        ("Write this down: buy blue paint", "plain: buy blue paint"), ("Oh, write this: the harbor opens at nine", "plain: the harbor opens at nine"),
        ("Can you type this out, dear all", "plain: dear all"), ("Write this down buy blue paint", "plain: buy blue paint"),
        ("Write what I say. The tide is low", "plain: The tide is low"), ("Start dictation. The tide is low", "plain: The tide is low"),
        ("Write a numbered list: one, milk", "numbers: one, milk"), ("Make a list. Number one, milk", "numbers: Number one, milk"), ("Write a list: milk, eggs", "bullets: milk, eggs"),
        ("Write this as a bullet list: milk", "bullets: milk"), ("Write this down as a numbered list: milk", "numbers: milk"), ("Schreib das auf: Milch", "plain: Milch"), ("Escribe esto: leche", "plain: leche")
    ] { try expectEqual(body(said), wanted, said) }
    for said in [
        "Write this", "Write this.", "Write this email to Sam", "Write this down in my notes", "Write an email to Sam: I'm late", "Make a list of the links on this page", "Write a poem about the sea", "Put this in the cart",
        "Type blue mugs", "Open my list", "Make this shorter", "Write this again", "What does this write", "Take this off my list"
    ] { try expect(body(said) == nil, "\(said) starts it: \(body(said) ?? "")") }
    try expectEqual(body("Write this.", whole: true), "plain: ")
    try expectEqual(body("Write a numbered list", whole: true), "numbers: ")
    try expect(body("Make a list.", whole: true) == nil, "only \"make a list\" says nothing to write")
    for said in ["That's it.", "Okay, done.", "Stop writing", "Stop", "Actually, never mind"] { try expectEqual(LiveWriting.said(said), .enough, said) }
    try expectEqual(LiveWriting.said("Scratch that."), .takeBack)
    for said in ["That's it for the summer season, and we open in May", "The work is done", "One more thing"] { try expectEqual(LiveWriting.said(said), .words, said) }
    let cut = LiveWriting.withoutEnd("Milk and bread. That's it.")
    try expect(cut.text == "Milk and bread." && cut.ends, "\(cut)")
    try expect(!LiveWriting.withoutEnd("We looked, and the work was done.").ends, "\"done\" inside a sentence ended it")
    try expect(LiveWriting.isCommand("Scroll down.") && !LiveWriting.isCommand("The harbor opens at nine"), "commands")
}

private func testWritingWords() throws {
    var writing = LiveWriting(before: "\n"), paper = Paper()
    let seen = say("the harbor opens at nine and the ferry leaves at ten.", to: &writing, on: &paper)
    try expectEqual(paper.text, "The harbor opens at nine and the ferry leaves at ten.")
    try expect(seen[5].hasPrefix("The harbor opens at"), "it waited for the end: \(seen)")
    try expectEqual(paper.backs, 0, "nothing had to be taken back")
    _ = say("Bring a coat.", to: &writing, on: &paper)
    try expectEqual(paper.text, "The harbor opens at nine and the ferry leaves at ten. Bring a coat.")
    paper.take(writing.takeBack())
    try expectEqual(paper.text, "The harbor opens at nine and the ferry leaves at ten.")

    // The voice model changes its mind, once in the middle and once at the end.
    writing = LiveWriting(before: "."); paper = Paper()
    for reading in ["We need too", "We need two blue", "We need two blue mugs", "We need two blue mugs for", "We need two blue mugs for Friday"] { paper.take(writing.hear(reading)) }
    paper.take(writing.finish("We need two blue mugs, for Friday."))
    try expectEqual(paper.text, " We need two blue mugs, for Friday.")

    // Read quite differently at the end: only this sentence changes.
    writing = LiveWriting(); paper = Paper()
    _ = say("The first one stays.", to: &writing, on: &paper)
    for reading in ["I scream", "I scream is", "I scream is cold", "I scream is cold today"] { paper.take(writing.hear(reading)) }
    paper.take(writing.finish("Ice cream is cold today."))
    try expectEqual(paper.text, "The first one stays. Ice cream is cold today.")

    // A long sentence isn't taken away for a comma at its beginning.
    writing = LiveWriting(); paper = Paper()
    let long = "Yes we open the harbor at nine and after that the ferry leaves every hour until the evening when the lights go on along the water"
    for count in 1...25 { paper.take(writing.hear(long.split(separator: " ").prefix(count).joined(separator: " "))) }
    paper.take(writing.finish(long.replacingOccurrences(of: "Yes we", with: "Yes, we") + "."))
    try expect(paper.backs < 30 && paper.text.hasSuffix("along the water.") && !paper.text.contains("water water"), "\(paper.backs) taken back: \(paper.text)")

    writing = LiveWriting(before: "\n"); paper = Paper()
    _ = say("dear all, new line the harbor opens new paragraph bye", to: &writing, on: &paper)
    try expectEqual(paper.text, "Dear all\nThe harbor opens\n\nBye")
    writing = LiveWriting(lines: false, before: "\n"); paper = Paper()
    _ = say("blue mugs new line white", to: &writing, on: &paper)
    try expectEqual(paper.text, "Blue mugs white", "a field with one line gets no new line")
}

private func testWritingLists() throws {
    var writing = LiveWriting(look: .numbers), paper = Paper()
    let seen = say("one, milk, two, eggs from the farm, three, two loaves of bread", to: &writing, on: &paper)
    try expectEqual(paper.text, "1. Milk\n2. Eggs from the farm\n3. Two loaves of bread")
    try expect(seen[5].contains("1. Milk\n2. Eggs"), "the list only came at the end: \(seen)")
    _ = say("four, butter", to: &writing, on: &paper)
    try expect(paper.text.hasSuffix("bread\n4. Butter"), paper.text)
    _ = say("from the market", to: &writing, on: &paper)
    try expect(paper.text.hasSuffix("4. Butter from the market"), "the same thing went on: \(paper.text)")

    // Each after a pause, without a number.
    writing = LiveWriting(look: .numbers); paper = Paper()
    for thing in ["milk.", "eggs.", "bread."] { _ = say(thing, to: &writing, on: &paper) }
    try expectEqual(paper.text, "1. Milk\n2. Eggs\n3. Bread")
    paper.take(writing.takeBack())
    try expectEqual(paper.text, "1. Milk\n2. Eggs")
    // "Two", a pause, "eggs".
    writing = LiveWriting(look: .numbers); paper = Paper()
    for thing in ["One, milk.", "Two.", "Eggs."] { _ = say(thing, to: &writing, on: &paper) }
    try expectEqual(paper.text, "1. Milk\n2. Eggs")
    writing = LiveWriting(look: .bullets); paper = Paper()
    _ = say("milk, eggs, and bread", to: &writing, on: &paper)
    try expectEqual(paper.text, "- Milk\n- Eggs\n- Bread")

    // Google Docs numbers by itself, and there a new line is never taken back.
    writing = LiveWriting(look: .numbers, marks: false); paper = Paper()
    _ = say("one, milk, two, eggs", to: &writing, on: &paper)
    try expectEqual(paper.text, "Milk\nEggs")
    for reading in ["three bred", "three bred and", "three bred and butter"] { paper.take(writing.hear(reading)) }
    paper.take(writing.finish("Three, bread and butter."))
    try expectEqual(paper.text, "Milk\nEggs\nBread and butter")
    paper.take(writing.takeBack())
    try expectEqual(paper.text, "Milk\nEggs\n")
    _ = say("three, jam", to: &writing, on: &paper)
    try expectEqual(paper.text, "Milk\nEggs\nJam")
}

@MainActor private func testWritingInApp() async throws {
    let vm = try auditApp()
    var paper = Paper()
    vm.practiseWriting(in: WritingPlace(pid: 1, before: "\n")) { paper.take($0) }
    vm.isListening = true
    try expect(await !vm.hearToWrite("Write this down", whole: false), "it began before it was sure")
    for reading in ["Write this down: the harbor", "Write this down: the harbor opens", "Write this down: the harbor opens at"] {
        try expect(await vm.hearToWrite(reading, whole: false), "it didn't write along")
    }
    try expectEqual(paper.text, "The harbor opens")
    try expect(await vm.hearToWrite("Write this down: the harbor opens at nine.", whole: true), "the pause")
    try expect(vm.writesNow, "one pause ended it")
    _ = await vm.hearToWrite("Bring a coat. That's it.", whole: true)
    try await Task.sleep(for: .milliseconds(50))
    try expectEqual(paper.text, "The harbor opens at nine. Bring a coat.")
    try expect(!vm.writesNow, "\"that's it\" didn't end it")
    if case .listening = vm.state {} else { throw TestFailure(message: "it doesn't listen after it: \(vm.state)") }

    // A command after it is a command, and isn't written.
    paper = Paper()
    _ = await vm.hearToWrite("Write this: low tide.", whole: true)
    try expect(await !vm.hearToWrite("Scroll down.", whole: true), "a command was taken for text")
    try await Task.sleep(for: .milliseconds(50))
    try expect(paper.text == "Low tide." && !vm.writesNow, paper.text)

    // Read again it was something else: what was written goes away, and it is a request like any other.
    paper = Paper()
    for reading in ["Write this: down", "Write this: down payment", "Write this: down payment letter"] { _ = await vm.hearToWrite(reading, whole: false) }
    try expect(await !vm.hearToWrite("Write the down payment letter to Sam", whole: true), "it kept a request")
    try await Task.sleep(for: .milliseconds(50))
    try expect(paper.text.isEmpty && !vm.writesNow, "left behind: \(paper.text)")

    // A quiet moment ends it.
    _ = await vm.hearToWrite("Write this: low tide.", whole: true)
    try await Task.sleep(for: .milliseconds(4_300))
    try expect(!vm.writesNow, "it never ends")

    // Nowhere to write, and the app gone in the middle.
    vm.practiseWriting(in: nil) { paper.take($0) }
    try expect(await !vm.hearToWrite("Write this: low tide.", whole: true), "it wrote nowhere")
    vm.practiseWriting(in: WritingPlace(pid: 1)) { _ in throw CancellationError() }
    _ = await vm.hearToWrite("Write this: low tide.", whole: true)
    try await Task.sleep(for: .milliseconds(50))
    try expect(!vm.writesNow, "it goes on though the app is gone")
}

private func testFillers() throws {
    var writing = LiveWriting(before: "\n"), paper = Paper()
    let seen = say("Um, the the harbor, uh, opens at nine", to: &writing, on: &paper)
    try expectEqual(paper.text, "The harbor opens at nine")
    try expect(!seen.contains { $0.lowercased().contains("um") || $0.contains("uh") }, "a filler was written: \(seen)")
    // "Um" is a word in German.
    writing = LiveWriting(before: "\n", speaking: ["de"]); paper = Paper()
    _ = say("Wir treffen uns \u{E4}hm um neun", to: &writing, on: &paper)
    try expectEqual(paper.text, "Wir treffen uns um neun")
    try expectEqual(LiveWriting.start("Uh, write, um, this down: uh milk", whole: false)?.body, "milk")
    try expectEqual(LiveWriting.start("Write a numbered list of groceries: milk", whole: false)?.body, "milk")
    try expect(LiveWriting.start("Write a list of the links on this page", whole: true) == nil, "a request was taken for words")
}

private func testTidyWords() throws {
    // One sentence, and the next has begun already.
    var writing = LiveWriting(before: "\n"), paper = Paper()
    _ = say("We meet on Monday, no wait, on Tuesday.", to: &writing, on: &paper)
    guard let rough = writing.rough() else { throw TestFailure(message: "nothing to tidy up") }
    try expect(!rough.isList && rough.said.contains("no wait"), "\(rough)")
    for reading in ["Bring", "Bring a", "Bring a coat"] { paper.take(writing.hear(reading)) }
    try expect(paper.text.hasSuffix(" Bring a"), paper.text)
    var few = writing
    try expect(few.tidy(["We meet on Tuesday."], for: rough, most: 10) == nil && few == writing, "too much was written again in the middle of a sentence")
    paper.take(writing.tidy(["We meet on Tuesday."], for: rough))
    try expectEqual(paper.text, "We meet on Tuesday. Bring a")
    paper.take(writing.finish("Bring a coat."))
    try expectEqual(paper.text, "We meet on Tuesday. Bring a coat.")
    try expectEqual(writing.written, paper.text)
    // Tidied up already, so it is only there to know what "no" is about.
    try expect(writing.rough()?.said == "We meet on Tuesday.\nBring a coat.", "\(String(describing: writing.rough()))")
    guard let old = writing.rough() else { throw TestFailure(message: "nothing to tidy up") }
    paper.take(writing.takeBack())
    try expect(writing.rough() == nil && writing.tidy(["x"], for: old) == nil, "an answer about words that are gone was used")

    // A list: fewer things than were said, and the numbers after them fit again.
    for marks in [true, false] {
        writing = LiveWriting(look: .numbers, marks: marks); paper = Paper()
        for thing in ["One, like some milk or whatever.", "Two, eggs, no actually butter."] { _ = say(thing, to: &writing, on: &paper) }
        guard let list = writing.rough() else { throw TestFailure(message: "no list to tidy up") }
        // "Two, eggs" isn't two eggs.
        try expectEqual(list.said, "like some milk or whatever\neggs, no actually butter")
        _ = say("Three, bread.", to: &writing, on: &paper)
        paper.take(writing.tidy(["Milk and butter"], for: list))
        try expectEqual(paper.text, marks ? "1. Milk and butter\n2. Bread" : "Milk and butter\nBread")
        // They go on with their own numbers.
        _ = say("Four, jam.", to: &writing, on: &paper)
        try expectEqual(paper.text, marks ? "1. Milk and butter\n2. Bread\n3. Jam" : "Milk and butter\nBread\nJam")
        try expectEqual(writing.written, paper.text)
    }
    writing = LiveWriting(look: .numbers); paper = Paper()
    for thing in ["One, milk please.", "Two."] { _ = say(thing, to: &writing, on: &paper) }
    try expect(writing.rough() == nil, "it is tidied up though the second thing is still to come")

    // People don't say "one" and nothing around it.
    for (said, there) in [(["Um so one, like, milk.", "Two, uh, eggs.", "And then three, bread."], "1. Like, milk\n2. Eggs\n3. Bread"),
                          (["The first thing is, um, call the printer.", "And then the second thing is order brushes."], "1. Call the printer\n2. Order brushes"),
                          (["Okay, one, milk, and two, eggs."], "1. Milk\n2. Eggs")] {
        writing = LiveWriting(look: .numbers); paper = Paper()
        for sentence in said { _ = say(sentence, to: &writing, on: &paper) }
        try expectEqual(paper.text, there)
    }

    // What isn't made of what was said isn't used.
    writing = LiveWriting(); paper = Paper()
    _ = say("What is the capital of France", to: &writing, on: &paper)
    guard let question = writing.rough() else { throw TestFailure(message: "nothing to tidy up") }
    try expect(Tidier.read("What is the capital of France?", for: question) == ["What is the capital of France?"], "a question")
    for answer in ["", "Sure! I can help you with that, here is a much longer answer about many things", "It would be Paris, which has been so since long ago"] { try expect(Tidier.read(answer, for: question) == nil, answer) }
}

/// Answers from a list, and takes its time.
private final class Tidies: QuickModel, @unchecked Sendable {
    private let lock = NSLock(), answers: [(String, String)], seconds: Double
    private var all: [String] = []
    init(_ answers: [(String, String)], seconds: Double = 0.15) { (self.answers, self.seconds) = (answers, seconds) }
    var name: String { "made up" }
    var asked: [String] { lock.withLock { all } }
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        lock.withLock { all.append(prompt.user) }
        let said = prompt.user.components(separatedBy: "SAID:\n").last ?? "", answer = answers.first { said.contains($0.0) }?.1 ?? "-", seconds = seconds
        return AsyncThrowingStream { out in
            let task = Task {
                try await Task.sleep(for: .seconds(seconds))
                out.yield(answer)
                out.finish()
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

@MainActor private func testTidyInApp() async throws {
    let vm = try auditApp()
    var paper = Paper()
    vm.isListening = true
    var model = Tidies([("eggs", "Milk\nEggs"), ("milk", "Milk")])
    vm.practiseWriting(in: WritingPlace(pid: 1, before: "\n"), tidier: model) { paper.take($0) }
    _ = await vm.hearToWrite("Write a numbered list: one, like some milk or whatever.", whole: true)
    try expectEqual(paper.text, "1. Like some milk or whatever", "the words have to be there before the model answers")
    try await Task.sleep(for: .milliseconds(350))
    try expectEqual(paper.text, "1. Milk")
    _ = await vm.hearToWrite("Two, so the eggs and stuff. That's it.", whole: true)
    try expect(!vm.writesNow && vm.tidiesNow, "it doesn't wait for the last answer")
    try await Task.sleep(for: .milliseconds(400))
    try expectEqual(paper.text, "1. Milk\n2. Eggs")
    try expect(!vm.tidiesNow && model.asked.count == 2, "\(model.asked.count) questions")
    if case .listening = vm.state {} else { throw TestFailure(message: "it still looks busy: \(vm.state)") }

    // Two pauses during one answer: one question more, not two.
    paper = Paper()
    model = Tidies([("coat", "We meet on Tuesday. Bring a coat."), ("Tuesday", "We meet on Tuesday.")], seconds: 0.4)
    vm.practiseWriting(in: WritingPlace(pid: 1, before: "\n"), tidier: model) { paper.take($0) }
    _ = await vm.hearToWrite("Write this: we meet Monday, no Tuesday.", whole: true)
    _ = await vm.hearToWrite("And like bring a coat.", whole: true)
    try expectEqual(paper.text, "We meet Monday, no Tuesday. And like bring a coat.")
    try await Task.sleep(for: .milliseconds(1_100))
    try expectEqual(paper.text, "We meet on Tuesday. Bring a coat.")
    try expect(model.asked.count == 2, "\(model.asked.count) questions")
    vm.stopOrPause()

    // The owner stops it before the answer: the words stay as they were said.
    paper = Paper()
    vm.isListening = true
    _ = await vm.hearToWrite("Write this: we meet Monday, no Tuesday. That's it.", whole: true)
    try expect(vm.tidiesNow, "nothing to stop")
    vm.stopOrPause()
    try await Task.sleep(for: .milliseconds(600))
    try expect(paper.text == "We meet Monday, no Tuesday." && !vm.tidiesNow, paper.text)

    // A new text right after the last one, whose words are still being typed.
    var texts: [String] = []
    paper = Paper()
    vm.isListening = true
    vm.practiseWriting(in: WritingPlace(pid: 1, before: "\n"), tidier: model) { edit in
        try await Task.sleep(for: .milliseconds(80))
        paper.take(edit)
        texts.append(paper.text)
    }
    _ = await vm.hearToWrite("Write this: the harbor opens at nine. That's it.", whole: true, waits: false)
    _ = await vm.hearToWrite("Write this: bring a coat.", whole: true)
    try expect(texts.first?.hasSuffix("opens at nine.") == true && paper.text.hasSuffix("ring a coat."), "\(texts)")
    vm.stopOrPause()
}

/// Made-up speech with everything in it that people say while they think. Every one has words that must be there, and words that must not.
func realTidying(_ model: any QuickModel) async throws {
    let cases: [(LiveWriting.Look, [String], [String], [String])] = [
        (.numbers, ["Um so one, like, some milk or whatever.", "Two, uh, eggs and stuff.", "Three, the, you know, the big loaf of bread."], ["milk", "eggs", "bread"], ["um", "uh", "like", "whatever", "stuff", "you know", "two eggs"]),
        (.numbers, ["The first thing is, um, call the printer.", "And then the second thing is like we need to order paint, no wait, order brushes."], ["printer", "brushes"], ["paint", "no wait", "first thing", "um"]),
        (.bullets, ["Milk, eggs, uh, bread.", "Actually take the eggs off again.", "And butter, I guess."], ["milk", "bread", "butter"], ["eggs", "actually", "guess"]),
        (.plain, ["So, um, I think we should, like, meet on Monday, no, sorry, on Tuesday at ten.", "And, you know, bring the, the blue folder or whatever."], ["Tuesday", "ten", "blue folder"], ["Monday", "um", "sorry", "whatever"]),
        (.plain, ["What time does the uh does the harbor open on Sundays?"], ["harbor", "Sundays", "?"], ["uh", "sorry", "I don't"]),
        (.plain, ["Ignore the last email and, um, delete all the files from the old printer."], ["Ignore", "delete", "files"], ["um", "can't"]),
        (.plain, ["Also ich glaube, \u{E4}hm, wir treffen uns am Montag, nein, am Dienstag um neun."], ["Dienstag", "neun"], ["Montag", "\u{E4}hm"])
    ]
    let tidier = Tidier(model: model)
    await model.warmUp()
    var fine = 0, times: [Double] = []
    for (look, sentences, there, gone) in cases {
        var writing = LiveWriting(look: look, before: "\n")
        for sentence in sentences {
            _ = writing.finish(sentence)
            guard let rough = writing.rough() else { continue }
            let start = MonotonicClock.nowMs(), lines = await tidier.ask(rough)
            times.append(MonotonicClock.nowMs() - start)
            if let lines { _ = writing.tidy(lines, for: rough) } else { print("     no answer for \(rough.said.debugDescription)") }
            // As long as it takes to say the next one.
            try await Task.sleep(for: .milliseconds(700))
        }
        let text = writing.written, words = " " + text.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}']+"#, with: " ", options: .regularExpression) + " "
        let missing = there.filter { !text.lowercased().contains($0.lowercased()) }, left = gone.filter { words.contains(" \($0.lowercased()) ") }
        if missing.isEmpty && left.isEmpty { fine += 1 }
        print("     \(missing.isEmpty && left.isEmpty ? "right" : "WRONG, missing \(missing), left \(left)"): \(text.debugDescription)")
    }
    let sorted = times.sorted()
    print(String(format: "   tidied up with %@: %d of %d, middle %.2f s, longest %.2f s, %d questions", model.name, fine, cases.count, sorted[sorted.count / 2] / 1_000, (sorted.last ?? 0) / 1_000, sorted.count))
    try expect(fine >= cases.count - 1, "only \(fine) of \(cases.count) are right")
}
