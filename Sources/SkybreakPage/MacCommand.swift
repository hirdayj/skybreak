import Foundation

/// Small things about the Mac itself. No page and no app has them, so a model would only look around for them. Whole sentences only:
/// "turn up the volume on the video" is about the video.
public enum MacCommand: Sendable, Equatable {
    case volume(Int), louder, quieter, mute, unmute, howLoud, battery, lock

    public static func parse(_ request: String) -> MacCommand? {
        var words = PageRisk.words(request).filter { !["my", "the", "a", "an", "bit", "little", "please", "s"].contains($0) }
        while let first = words.first, ["hey", "ok", "okay", "so", "and", "can", "could", "would", "you", "just"].contains(first) { words.removeFirst() }
        while let last = words.last, ["now", "right", "more", "today"].contains(last) { words.removeLast() }
        if words.suffix(2) == ["on", "mac"] || words.suffix(2) == ["of", "mac"] { words.removeLast(2) }
        let line = words.joined(separator: " ")
        if let level = level(words, request) { return level }
        // Not "louder" or "turn it up": that is said to anybody, and the microphone is always on. And "mute" alone is often about a call.
        switch line {
        case "turn up volume", "turn volume up", "volume up", "turn up sound", "turn sound up", "increase volume", "raise volume": return .louder
        case "turn down volume", "turn volume down", "volume down", "turn down sound", "turn sound down", "decrease volume", "lower volume": return .quieter
        case "mute mac", "mute sound", "mute volume", "mute computer", "turn off sound", "turn sound off": return .mute
        case "unmute mac", "unmute sound", "unmute volume", "unmute computer", "turn on sound", "turn sound on": return .unmute
        case "what volume", "what is volume", "what volume at", "how loud is volume": return .howLoud
        case "lock screen", "lock mac", "lock computer", "lock laptop", "lock macbook": return .lock
        case "how much battery do i have left", "how much battery do i have", "how much battery is left", "how much battery left", "what battery", "what is battery", "what battery level", "what is battery level",
             "what battery at", "battery level", "how battery", "how is battery", "check battery", "check battery level", "how full is battery", "is mac charging", "is battery charging": return .battery
        default: return nil
        }
    }

    /// "Volume to 40 percent", "set the volume to 40%".
    private static func level(_ words: [String], _ request: String) -> MacCommand? {
        var rest = words
        if let first = rest.first, ["set", "turn", "put", "change"].contains(first) { rest.removeFirst() }
        guard rest.first == "volume" else { return nil }
        rest.removeFirst()
        if let first = rest.first, ["to", "at", "up", "down"].contains(first) { rest.removeFirst() }
        if rest.first == "to" { rest.removeFirst() }
        if rest.last == "percent" { rest.removeLast() }
        guard rest.count == 1 else { return nil }
        if let named = ["max": 100, "maximum": 100, "full": 100, "half": 50, "zero": 0][rest[0]] { return .volume(named) }
        return Int(rest[0]).flatMap { (0...100).contains($0) ? .volume($0) : nil }
    }

    /// What `pmset -g batt` writes, in one sentence. A Mac without a battery has no percentage.
    public static func battery(from text: String) -> String {
        guard let share = text.range(of: #"\d{1,3}%"#, options: .regularExpression) else { return "This Mac has no battery." }
        var out = "The battery is at \(text[share])"
        let line = text[share.upperBound...].lowercased()
        let time = line.range(of: #"\d+:\d\d(?= remaining)"#, options: .regularExpression).map { line[$0].split(separator: ":").compactMap { Int($0) } } ?? []
        let left = time.count == 2 && time[0] + time[1] > 0 ? Self.spoken(time[0], time[1]) : nil
        if line.contains("discharging") { return out + (left.map { ", with about \($0) left." } ?? ".") }
        if line.contains("charged") || text[share] == "100%" { return out + ", and it's plugged in." }
        if line.contains("charging"), !line.contains("not charging") { out += " and charging" + (left.map { ", full in about \($0)" } ?? "") } else { out += ", plugged in but not charging" }
        return out + "."
    }
    private static func spoken(_ hours: Int, _ minutes: Int) -> String {
        [hours > 0 ? "\(hours) hour\(hours == 1 ? "" : "s")" : nil, minutes > 0 ? "\(minutes) minute\(minutes == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: " and ")
    }
}
