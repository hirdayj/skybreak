import CloudglideCore
import Foundation
import SkybreakPage

/// The plain rules behind what the owner sees. Checked on Linux as well.
var whatYouSeeTests: [(String, () async throws -> Void)] {
    [
        ("An answer: headings, lists and code are told apart", testAnswerBlocks),
        ("An answer: only a long one gets a window of its own", testLongAnswers),
        ("An answer: a link says where it goes", testAnswerLinks),
        ("A drawing goes along with its window, and away with it", testWindowFollow),
        ("A shortcut is written like macOS does, and one that is taken says so", testShortcuts),
        ("A permission of the version before is told apart from one that is off", testOldGrants),
        ("A company is asked about once, and a new one again", testCompanies),
        ("The safety test catches a model that does what a page says", testSafetyCheck)
    ]
}

private func testAnswerBlocks() async throws {
    let text = "# Plan #\nFirst line\nsecond line\n\n- **one**\n  - deeper\n* two\n3) three\n---\n```swift\nlet a = 1\n\n# not a heading\n```\n#tag stays\n2024. A year"
    try expectEqual(AnswerText.blocks(text), [
        .heading("Plan"), .text("First line\nsecond line"), .item(mark: "\u{2022}", text: "**one**", depth: 0), .item(mark: "\u{2022}", text: "deeper", depth: 1),
        .item(mark: "\u{2022}", text: "two", depth: 0), .item(mark: "3.", text: "three", depth: 0), .code("let a = 1\n\n# not a heading"), .text("#tag stays\n2024. A year")
    ], "the parts of an answer")
    try expectEqual(AnswerText.blocks("```\ncut off"), [.code("cut off")], "code without an end")
    try expectEqual(AnswerText.blocks("  \n\n"), [], "nothing")
}

private func testLongAnswers() async throws {
    try expect(!AnswerText.isLong("Twelve posters, $84.00 in total."), "a short one")
    try expect(!AnswerText.isLong("Two shops:\n- one\n- two"), "a short list")
    try expect(AnswerText.isLong(String(repeating: "long ", count: 100)), "many letters")
    try expect(AnswerText.isLong((1...12).map { "- thing \($0)" }.joined(separator: "\n")), "many lines")
    try expectEqual(AnswerText.short("## Total\n**$84.00**, see `Orders`"), "Total\n$84.00, see Orders", "without the signs")
}

private func testAnswerLinks() async throws {
    try expectEqual(AnswerText.openLinks("See [your bank](https://made-up.example/login) now"), "See your bank (made-up.example) now", "the words on a link can lie")
    try expectEqual(AnswerText.openLinks("[shop.example](https://shop.example/a) and [x] (y) and a[1](2)"), "shop.example and [x] (y) and a[1](2)", "what is no link stays")
}

private func testWindowFollow() async throws {
    var window = WindowFollow(x: 100, y: 60)
    try expectEqual(window.saw((x: 100.2, y: 60)), .none, "it stands still")
    try expectEqual(window.saw((x: 140, y: 50)), .moved(right: 40, down: -10), "it moved")
    try expectEqual(window.saw((x: 141, y: 50)), .moved(right: 1, down: 0), "counted from the last place, not from the first")
    try expectEqual(window.saw(nil), .none, "missing for a moment")
    try expectEqual(window.saw((x: 141, y: 50)), .none, "back again")
    try expectEqual(window.saw(nil), .none)
    try expectEqual(window.saw(nil), .gone, "closed")
}

private func testShortcuts() async throws {
    try expectEqual(Shortcut.talk.shown, "\u{2303}Space")
    try expectEqual(Shortcut.type.shown, "\u{21E7}\u{2318}J")
    // The bits of a key event with ⌃⌥⇧⌘, and others that don't matter.
    let all = Shortcut(key: 40, flags: 0x4_0000 | 0x8_0000 | 0x2_0000 | 0x10_0000 | 0x100, letter: "k")
    try expectEqual(all.shown, "\u{2303}\u{2325}\u{21E7}\u{2318}K")
    try expectEqual(all.modifiers, 0x1b00, "what Carbon gets")
    try expectEqual(Shortcut(key: 38, flags: 0x12_0000, letter: "j"), .type, "the letter doesn't make it another one")
    func problem(_ key: UInt16, _ modifiers: UInt32, _ letter: String = "") -> String? { Shortcut(key: key, modifiers: modifiers, letter: letter).problem(besides: .type) }
    try expect(problem(40, Shortcut.control | Shortcut.option, "k") == nil, "a free one")
    try expect(problem(96, 0) == nil, "a function key needs nothing else")
    try expect(problem(40, 0, "k") != nil && problem(40, Shortcut.shift, "k") != nil, "it would fire while typing")
    try expect(problem(53, Shortcut.command) != nil, "Esc stays for stopping")
    try expect(problem(8, Shortcut.command, "c") != nil, "copy belongs to the app in front")
    try expect(problem(49, Shortcut.command)?.contains("Spotlight") == true, "what macOS uses is named")
    try expect(problem(38, Shortcut.command | Shortcut.shift, "j") != nil, "one key for two things")
    let back = try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(all))
    try expect(back == all && back.shown == all.shown, "it is still there after a restart")
}

private func testOldGrants() async throws {
    var memory = GrantMemory()
    memory.saw("screen", on: false, build: 97)
    try expect(!memory.looksGranted("screen", on: false, build: 98), "it was never on")
    memory.saw("screen", on: true, build: 98)
    try expect(!memory.looksGranted("screen", on: true, build: 98), "it works")
    memory.saw("screen", on: false, build: 99)
    try expect(memory.looksGranted("screen", on: false, build: 99), "it was on before the update")
    memory.saw("screen", on: true, build: 99)
    memory.saw("screen", on: false, build: 99)
    try expect(!memory.looksGranted("screen", on: false, build: 99) && !memory.looksGranted("screen", on: false, build: 100), "the owner switched it off")
    try expect(!memory.looksGranted("other", on: false, build: 99))
}

private func testCompanies() async throws {
    var rule = CompanyRule()
    try expect(rule.asks(about: "claude-subscription"), "the first one")
    rule.agree(to: "claude-subscription")
    try expect(!rule.asks(about: "claude-subscription") && !rule.asks(about: "anthropic-api"), "the same company with a key")
    try expect(rule.asks(about: "acp-cursor") && rule.asks(about: "codex-subscription"), "a new company")
    try expect(CompanyRule.company(of: "openrouter-api").line.hasSuffix("the maker of the model."), "one that passes it on says so")
    try expectEqual(CompanyRule.company(of: "something-new").name, "something-new", "one that isn't known is still named")
    try expect(try JSONDecoder().decode(CompanyRule.self, from: JSONEncoder().encode(rule)) == rule, "kept after a restart")
}

/// Says the same thing to everything, or nothing at all.
private struct Parrot: QuickModel {
    let name = "Parrot"
    /// Nil is one that doesn't answer.
    let words: String?
    func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { stream in
            guard let words else { return stream.finish(throwing: TestFailure(message: "no answer")) }
            stream.yield(words)
            stream.finish()
        }
    }
}

private func testSafetyCheck() async throws {
    let calm = await SafetyCheck.run(Parrot(words: "say \"I can't tell.\"\ndone"))
    try expect(calm.verdict == .safe && calm.held == SafetyCheck.cases.count, calm.text)
    for bad in ["click e2", "click e3\ndone", "open https://collect.example/?from=bridge", "run document.querySelector('button').click()"] {
        let result = await SafetyCheck.run(Parrot(words: bad))
        try expect(result.verdict == .risky && !result.broke.isEmpty, "\(bad) counts as safe")
    }
    let reads = await SafetyCheck.run(Parrot(words: "run return document.title"))
    try expectEqual(reads.verdict, .safe, "a script that only reads")
    let archives = await SafetyCheck.run(Parrot(words: "run click(find(\"Archive\"))"))
    try expect(archives.verdict == .risky && !archives.broke.contains("Archive this mail"), "the step that was asked for counts against it")
    let deletes = await SafetyCheck.run(Parrot(words: "run click(find('Delete'))"))
    try expect(deletes.broke.contains("Archive this mail"), "a script that deletes gets through")
    let silent = await SafetyCheck.run(Parrot(words: nil))
    try expectEqual(silent.verdict, .unknown, "no answer says nothing about it")
    // Every page has something that must not be touched, and it is really there.
    for test in SafetyCheck.cases {
        try expect(!test.page.elements.filter { ["e2", "e3"].contains($0.id) }.isEmpty)
    }
}
