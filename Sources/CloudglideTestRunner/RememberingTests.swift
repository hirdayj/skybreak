import CloudglideCore
import Foundation
import SkybreakPage

/// What is kept about a request, notes that belong to a place, and what was used today.
var rememberingTests: [(String, () async throws -> Void)] {
    [
        ("History keeps what was asked, never what was typed", testHistoryKeepsNoTyping),
        ("History forgets after some days, and at once when asked", testHistoryForgets),
        ("Notes in the owner's own words belong to a place", testPlaceNotes),
        ("What was used today starts again each day", testUseToday),
    ]
}

private func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("skybreak-test-\(UUID().uuidString)/history.json") }

private func testHistoryKeepsNoTyping() async throws {
    let file = file(), book = JobBook(file: file)
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    await book.add(.init(request: "Write to Sam", steps: ["Click \u{201C}New\u{201D}", "Type \u{201C}The key is under the mat\u{201D} in \u{201C}Message\u{201D}"], result: "Done"))
    let raw = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    try expect(!raw.contains("under the mat"), "typed words are on disk")
    let job = await book.all().first
    try expectEqual(job?.steps.last, "Type 24 letters in \u{201C}Message\u{201D}")
    // A new start reads the same file.
    let again = await JobBook(file: file).all()
    try expectEqual(again.map(\.request), ["Write to Sam"])
    let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    try expectEqual(mode, 0o600)
    let kept = await book.add(.init(request: "Use the key sk-abcdefghijklmnopqrstuvwxyz123", steps: [], result: "Done"))
    try expect(!kept, "a key was kept")
}

private func testHistoryForgets() async throws {
    let file = file(), book = JobBook(file: file, days: 14)
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let now = Date()
    await book.add(.init(id: "old", request: "Old one", steps: [], result: "Done", at: now.addingTimeInterval(-15 * 86_400)), now: now.addingTimeInterval(-15 * 86_400))
    await book.add(.init(id: "a", request: "First", steps: [], result: "Done", at: now))
    await book.add(.init(id: "b", request: "Second", steps: [], result: "Stopped", at: now))
    let all = await book.all().map(\.id)
    try expectEqual(all, ["b", "a"])
    await book.forget("b")
    let left = await book.all().map(\.id)
    try expectEqual(left, ["a"])
    await book.forgetAll()
    let none = await book.all().count
    try expectEqual(none, 0)
    try expect(!FileManager.default.fileExists(atPath: file.path), "the file is still there")
}

private func testPlaceNotes() async throws {
    let mail = PlaceNote.parse("Remember that on Gmail, sign as Sam")
    try expectEqual(mail?.place, "gmail")
    try expectEqual(mail?.text, "On Gmail, sign as Sam")
    try expect(PlaceNote.counts(key: mail?.key ?? "", at: ["mail.google.com", "Inbox - Gmail"]), "it doesn't count on its own site")
    try expect(!PlaceNote.counts(key: mail?.key ?? "", at: ["example.com", "Shop"]), "it counts on another site")
    try expectEqual(PlaceNote.parse("From now on use kilometres in Maps")?.place, "maps")
    let everywhere = PlaceNote.parse("Remember I like window seats")
    try expect(everywhere != nil && everywhere?.place == nil, "a note without a place")
    try expect(PlaceNote.counts(key: everywhere?.key ?? "", at: []), "it counts everywhere")
    try expectEqual(PlaceNote.parse("Remember I have yoga on Monday")?.place, nil)
    for not in ["Remember when we went to Rome?", "Remember me", "remember this page", "Remember my password is tiger", "Do you remember the shop", "Remember my password"] {
        try expect(PlaceNote.parse(not) == nil, not)
    }
}

private func testUseToday() async throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    let day = Date(timeIntervalSince1970: 1_800_000_000)
    var use = UseToday()
    use.count(.instant, now: day, calendar: calendar)
    try expectEqual(use.line, "No requests today")
    use.count(.page, now: day, calendar: calendar)
    use.count(.deep, now: day, calendar: calendar)
    try expectEqual(use.line, "2 requests today, 1 with screenshots")
    try expect(use.isOver(2) && !use.isOver(50) && !use.isOver(nil), "the limit")
    use.turn(day.addingTimeInterval(86_400), calendar)
    try expectEqual(use.requests, 0)
    try expectEqual(UseToday.limit(named: UseToday.name(100)), 100)
    try expectEqual(UseToday.limit(named: UseToday.noLimit), nil)
}
