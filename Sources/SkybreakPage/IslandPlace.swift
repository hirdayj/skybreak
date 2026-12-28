/// Where the island and the words next to it fit on the screen. Plain numbers, so that Linux can test it.
public enum IslandPlace {
    /// How far to move sideways so that nothing hangs off the screen. `left` and `right` are how far it reaches from its middle.
    public static func shift(left: Double, right: Double, roomLeft: Double, roomRight: Double) -> Double {
        // Wider than the screen: the same amount hangs off on both sides.
        if left + right > roomLeft + roomRight { return ((roomRight - right) - (roomLeft - left)) / 2 }
        return max(0, left - roomLeft) - max(0, right - roomRight)
    }

    /// The words stand on the right, and on the left when there is more room.
    public static func wordsGoRight(reach: Double, roomLeft: Double, roomRight: Double, wanted: Double = 390) -> Bool {
        roomRight - reach >= wanted || roomRight >= roomLeft
    }
}

/// The strip with your words. A word is sure once two guesses in a row agree on it.
public enum SureWords {
    /// How many letters at the start of `now` are sure.
    public static func sure(_ before: String, _ now: String) -> Int {
        let old = before.split(separator: " "), new = now.split(separator: " ")
        var end = now.startIndex
        for (a, b) in zip(old, new) {
            guard plain(a) == plain(b) else { break }
            end = b.endIndex
        }
        return now.distance(from: now.startIndex, to: end)
    }

    /// "Mug" and "mug," are the same word.
    private static func plain(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
}
