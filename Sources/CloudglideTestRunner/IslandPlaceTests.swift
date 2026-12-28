import SkybreakPage

var islandPlaceTests: [(String, () async throws -> Void)] {
    [
        ("The island never hangs off the screen", testIslandStaysOnScreen),
        ("A word is sure once two guesses agree", testSureWords),
        ("The dust keeps drifting and never lines up", testDrift)
    ] + whatYouSeeTests + jobPlanTests
}

private func testIslandStaysOnScreen() async throws {
    try expectEqual(IslandPlace.shift(left: 215, right: 215, roomLeft: 480, roomRight: 480), 0, "in the middle")
    try expectEqual(IslandPlace.shift(left: 215, right: 215, roomLeft: 73, roomRight: 480), 142, "at the left edge it moves right")
    try expectEqual(IslandPlace.shift(left: 215, right: 215, roomLeft: 480, roomRight: 73), -142, "at the right edge it moves left")
    try expectEqual(IslandPlace.shift(left: 300, right: 300, roomLeft: 200, roomRight: 300), 50, "too wide: the same amount hangs off on both sides")
    try expect(IslandPlace.wordsGoRight(reach: 73, roomLeft: 480, roomRight: 480))
    try expect(!IslandPlace.wordsGoRight(reach: 73, roomLeft: 480, roomRight: 73), "no room on the right")
    try expect(IslandPlace.wordsGoRight(reach: 73, roomLeft: 300, roomRight: 300), "a small screen: right, as always")
}

private func testSureWords() async throws {
    func sure(_ before: String, _ now: String) -> String { String(now.prefix(SureWords.sure(before, now))) }
    try expectEqual(sure("", "Find a"), "")
    try expectEqual(sure("Find a", "Find a blue mug"), "Find a")
    try expectEqual(sure("Find a blue mug", "Find a blue mug, please"), "Find a blue mug,")
    try expectEqual(sure("Find the", "Find a blue mug"), "Find", "a guess that changed isn't sure yet")
    try expectEqual(sure("Open it", ""), "")
}

private func testDrift() async throws {
    var swarm = DriftSwarm()
    var specks = [DriftSwarm.Speck](repeating: DriftSwarm.Speck(), count: DriftSwarm.count)
    /// In how many small squares there is a speck. Dust that was swept into a few lines fills hardly any.
    func filled() -> Int {
        var squares = Set<Int>()
        for speck in specks where speck.look.x > 0.02 {
            let column = Int((speck.place.x + 120) / 10), row = Int((speck.place.y + 120) / 10)
            squares.insert(column * 100 + row)
        }
        return squares.count
    }
    swarm.write(to: &specks, across: 100, down: 100)
    let first = filled(), before = specks
    for _ in 0..<1_800 { swarm.step(ms: 50, hearing: 0, working: 0, level: 0) }
    swarm.write(to: &specks, across: 100, down: 100)
    let later = filled()
    try expect(first > 260 && later > 260, "after a minute and a half it fills \(later) squares, at first \(first)")
    var moved = 0
    for i in specks.indices {
        let place = specks[i].place, strength = specks[i].look.x
        if place != before[i].place { moved += 1 }
        try expect(abs(place.x) < 200 && abs(place.y) < 200, "a speck got lost")
        try expect(strength >= 0 && strength <= 1, "a speck is too strong")
    }
    try expect(moved == specks.count, "some stand still")
    // Blue is carried along everywhere. It never gathers on one side and goes round.
    for _ in 0..<40 {
        for _ in 0..<5 { swarm.step(ms: 16, hearing: 0, working: 1, level: 0) }
        swarm.write(to: &specks, across: 100, down: 100)
        var all = [0, 0, 0, 0], blue = [0, 0, 0, 0]
        for speck in specks {
            let side = (speck.place.x > 0 ? 1 : 0) + (speck.place.y > 0 ? 2 : 0)
            all[side] += 1
            if speck.look.y > 0.5 { blue[side] += 1 }
        }
        for side in 0..<4 where all[side] > 200 {
            let share = Double(blue[side]) / Double(all[side])
            try expect(share > 0.2 && share < 0.48, "\(share) of one side is blue")
        }
    }
}
