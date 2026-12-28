import CloudglideCore
import Foundation

/// Words that are written down while they are still being said: "Write this down: ...". No model is asked for that. What a model tidies up
/// afterwards, in the background, takes the place of what was written: see `Tidying.swift`. The voice model reads a sentence
/// again and again while it grows, and changes its mind about the newest words. So a word is written when two readings in a row agree on it and
/// another one came after it. The last reading, at the pause, puts right what is still wrong.
public struct LiveWriting: Sendable, Equatable {
    public enum Look: Sendable, Equatable { case plain, bullets, numbers }
    /// So many characters away before the cursor, and then these.
    public struct Edit: Sendable, Equatable {
        public let back: Int, add: String
        public init(back: Int, add: String) { (self.back, self.add) = (back, add) }
        public var isNothing: Bool { back == 0 && add.isEmpty }
    }
    public enum Said: Sendable, Equatable {
        case words
        /// "That's it".
        case enough
        /// "Scratch that".
        case takeBack
    }

    public let look: Look
    /// One line only: a search field, or a window for commands, where a new line would send it.
    private let lines: Bool
    /// The place makes the marks of a list itself, as Google Docs does.
    private let marks: Bool
    /// What was there right before the cursor. Nil when nobody knows.
    private let before: Character?
    /// The sentences that are finished, and what is written of the one that is being said.
    private var done: [Sentence] = []
    public private(set) var now = ""
    private var last: [String] = []
    /// The first thing of a list began with "one", so only a number begins the next.
    private var counts = false
    /// "Two", and then a pause: the next words are that thing.
    private var isDue = false
    struct Sentence: Sendable, Equatable {
        let id: Int
        /// The words as they were said, for reading them again.
        let said: [String]
        var text = "", items = 0, counts = false, isDue = false
        /// A new thing on the list, not more about the one before.
        var begins = true
        /// What it puts on a list, without the "two" before it. A model takes that for "two eggs".
        var things: [String] = []
        /// What a model made of it: one paragraph or one thing for each line.
        var tidy: [String]?
    }
    private var number = 0
    /// The words that `now` shows.
    private var shown: [String] = []
    /// "Um" is a word in German and Portuguese, so it depends on what the owner speaks.
    private let fillers: Set<String>

    public init(look: Look = .plain, lines: Bool = true, marks: Bool = true, before: Character? = nil, speaking: [String] = []) {
        (self.look, self.lines, self.marks, self.before) = (look, lines, marks, before)
        fillers = Self.fillers(speaking: speaking)
    }

    public var written: String { done.map(\.text).joined() + now }
    public var isEmpty: Bool { written.isEmpty }

    // MARK: - While it is being said

    /// The sentence so far. Nil when there is nothing new that is certain.
    public mutating func hear(_ body: String) -> Edit? {
        let words = Self.without(fillers, Self.tokens(body))
        let same = zip(words, last).prefix { Self.letters($0) == Self.letters($1) }.count
        last = words
        var kept = Array(words.prefix(max(0, min(same, words.count - 1))))
        // "New" can become "new line", and "two" the next thing on the list.
        while let end = kept.last.map(Self.letters), Self.maybeMore.contains(end)
            || look != .plain && (Self.number(end) != nil || Self.leadIn.contains(end) || Self.points.contains(end) && kept.dropLast().last.flatMap(Self.number) != nil) { kept.removeLast() }
        guard !kept.isEmpty else { return nil }
        var target = layout(kept).text
        while let end = target.last, ".,;:!?\u{2026}-".contains(end) || end.isWhitespace { target.removeLast() }
        guard target != now, !target.isEmpty else { return nil }
        let edit = edit(to: target)
        // A small change is made at once. A big one waits for the pause, or the text would jump back and forth.
        guard edit.back <= 24, !(edit.add.isEmpty && edit.back > 0) else { return nil }
        now = written(after: edit)
        shown = kept
        return edit
    }

    /// The whole sentence, after the pause.
    public mutating func finish(_ body: String) -> Edit {
        let words = Self.without(fillers, Self.tokens(body))
        let laid = layout(words)
        let edit = edit(to: laid.text)
        now = written(after: edit)
        number += 1
        done.append(Sentence(id: number, said: words, text: now, items: laid.items, counts: laid.counts, isDue: laid.isDue, begins: laid.begins, things: laid.things))
        counts = laid.counts
        isDue = laid.isDue
        (now, last, shown) = ("", [], [])
        return edit
    }

    /// The sentence that is being said was something else.
    public mutating func drop() -> Edit {
        defer { (now, last, shown) = ("", [], []) }
        return Edit(back: now.count, add: "")
    }

    /// "Scratch that": the last whole sentence goes. In a list that makes its own marks only the words do.
    public mutating func takeBack() -> Edit {
        let open = drop()
        guard let gone = done.popLast() else { return open }
        counts = done.last?.counts ?? false
        isDue = done.last?.isDue ?? false
        guard look != .plain, !marks, let line = gone.text.lastIndex(of: "\n") else { return Edit(back: open.back + gone.text.count, add: "") }
        let words = gone.text[gone.text.index(after: line)...]
        number += 1
        done.append(Sentence(id: number, said: [], text: String(gone.text[...line]), items: gone.items - 1, counts: counts, isDue: true, begins: gone.begins))
        isDue = true
        return Edit(back: open.back + words.count, add: "")
    }

    private func edit(to target: String) -> Edit {
        var from = now.startIndex
        var base = target.startIndex
        if look != .plain, !marks, let line = now.lastIndex(of: "\n") {
            // Taking a new line away does something else in a real list, so what is above stays.
            let above = now[...line].filter { $0 == "\n" }.count
            var seen = 0
            guard let same = target.indices.first(where: { if target[$0] == "\n" { seen += 1 }; return seen == above }) else { return Edit(back: 0, add: "") }
            from = now.index(after: line)
            base = target.index(after: same)
        }
        let old = now[from...], new = target[base...]
        let same = zip(old, new).prefix { $0 == $1 }.count
        let back = old.count - same
        if back > 80, Self.letters(String(new)).hasPrefix(Self.letters(String(old))) {
            // Only a comma or a capital, far back. Not worth taking half a page away for.
            var left = Self.letters(String(old)).count
            let rest = new.drop { sign in
                guard left > 0 else { return false }
                left -= Self.letters(String(sign)).count
                return true
            }
            return Edit(back: 0, add: String(rest))
        }
        return Edit(back: back, add: String(new.dropFirst(same)))
    }
    private func written(after edit: Edit) -> String { String(now.dropLast(edit.back)) + edit.add }

    // MARK: - How it looks

    private func layout(_ words: [String]) -> (text: String, items: Int, counts: Bool, isDue: Bool, begins: Bool, things: [String]) {
        let items = done.reduce(0) { $0 + $1.items }, so = done.map(\.text).joined()
        guard look != .plain else { return (sentence(words, after: so), 0, false, false, true, []) }
        var things: [[String]] = [[]], counts = counts, at = 0, wasMark = words.isEmpty && isDue
        // Goes on with the thing before the pause, unless something says that a new one begins.
        var begins = !counts || isDue || items == 0
        while at < words.count {
            let number = items + things.filter { !$0.isEmpty }.count - (begins || things[0].isEmpty ? 0 : 1) + 1
            if !wasMark, let length = Self.mark(words[at...], number: number...(counts && at == 0 ? number + 3 : number), strict: !(counts || number == 1)) {
                if number == 1 { counts = true }
                if things.last?.isEmpty == false { things.append([]) } else if things.count == 1 { begins = true }
                at += length
                wasMark = true
                continue
            }
            wasMark = false
            things[things.count - 1].append(words[at])
            // "Milk, eggs, bread", without numbers.
            if !counts, let end = words[at].last, ",.;".contains(end), at + 1 < words.count {
                if ["and", "und", "y", "et", "en", "e"].contains(Self.letters(words[at + 1])), at + 2 < words.count { at += 1 }
                things.append([])
            }
            at += 1
        }
        let named = things.map(Self.thing)
        var out = "", total = items
        for (place, name) in named.enumerated() where !name.isEmpty {
            if place == 0, !begins { out += " " + name; continue }
            total += 1
            let mark = marks ? (look == .numbers ? "\(total). " : "- ") : ""
            // Its line is there already.
            let isOpen = so.isEmpty && out.isEmpty || out.isEmpty && so.hasSuffix("\n")
            out += (isOpen ? "" : lines ? "\n" : " ") + mark + name.prefix(1).uppercased() + name.dropFirst()
        }
        return (out, total - items, counts, wasMark, begins, named.filter { !$0.isEmpty })
    }

    /// Puts what a model made of some sentences in their place. What came after them stays, with its numbers made to fit.
    /// `most`: so many letters may be typed again. Nil when it is more, or when those sentences aren't there any more.
    mutating func replace(_ ids: ClosedRange<Int>, with tidy: [String], most: Int) -> Edit? {
        guard let first = done.firstIndex(where: { $0.id == ids.lowerBound }), let end = done.firstIndex(where: { $0.id == ids.upperBound }), first <= end else { return nil }
        let old = written, was = self, later = done[(end + 1)...], one = done[end], begins = done[first].begins, open = shown
        done.removeSubrange(first...)
        func put(_ sentence: Sentence) {
            var sentence = sentence
            if let lines = sentence.tidy {
                (sentence.text, sentence.items) = render(lines)
            } else if !sentence.said.isEmpty {
                let laid = layout(sentence.said)
                (sentence.text, sentence.items, sentence.counts, sentence.isDue, sentence.begins, sentence.things) = laid
            }
            done.append(sentence)
            (counts, isDue) = (sentence.counts, sentence.isDue)
        }
        put(Sentence(id: one.id, said: one.said, counts: one.counts, isDue: one.isDue, begins: begins, tidy: tidy))
        for sentence in later { put(sentence) }
        if !now.isEmpty {
            now = layout(open).text
            while let end = now.last, ".,;:!?\u{2026}-".contains(end) || end.isWhitespace { now.removeLast() }
        }
        let same = zip(old, written).prefix { $0 == $1 }.count
        let edit = Edit(back: old.count - same, add: String(written.dropFirst(same)))
        guard edit.back + edit.add.count <= most else { self = was; return nil }
        return edit
    }

    private func render(_ tidy: [String]) -> (String, Int) {
        let so = done.map(\.text).joined(), items = done.reduce(0) { $0 + $1.items }
        guard look != .plain else {
            guard !tidy.isEmpty else { return ("", 0) }
            let text = tidy.joined(separator: lines ? "\n" : " ")
            return (((so.last ?? before).map { $0.isWhitespace || "([{\u{201C}\u{2018}\"".contains($0) } ?? true ? "" : " ") + text, 0)
        }
        var out = ""
        for (at, thing) in tidy.enumerated() {
            let isOpen = out.isEmpty && (so.isEmpty || so.hasSuffix("\n"))
            out += (isOpen ? "" : lines ? "\n" : " ") + (marks ? (look == .numbers ? "\(items + at + 1). " : "- ") : "") + thing
        }
        return (out, tidy.count)
    }

    /// What has not been tidied yet, with a little of what is before it: "no wait, Tuesday" can be about the last sentence.
    /// Nil when there is nothing to do, or something is still missing after "two".
    public func rough() -> Rough? {
        guard let first = done.firstIndex(where: { $0.tidy == nil && !$0.said.isEmpty }), !isDue, let last = done.last,
              done[first...].reduce(0, { $0 + ($1.tidy == nil ? $1.said.count : 0) }) > 1 else { return nil }
        func words(_ sentence: Sentence) -> String { sentence.tidy?.joined(separator: "\n") ?? (look == .plain ? sentence.said.joined(separator: " ") : sentence.things.joined(separator: "\n")) }
        var from = max(0, first - 1)
        // "Take the eggs off again" can be about anything on a list.
        while look != .plain, from > 0, done[(from - 1)...].reduce(0, { $0 + words($1).count }) < 800 || !done[from].begins { from -= 1 }
        return Rough(isList: look != .plain, before: String(done[..<from].map(\.text).joined().suffix(300)),
                     said: done[from...].reduce(into: "") { all, one in
                         let new = words(one)
                         // More about the thing before the pause stays on its line.
                         if !new.isEmpty { all += (all.isEmpty ? "" : one.begins ? "\n" : " ") + new }
                     }, ids: done[from].id...last.id)
    }

    private func sentence(_ words: [String], after so: String) -> String {
        var out = "", newLine = false, at = 0
        while at < words.count {
            let two = words[at...].prefix(2).map(Self.letters)
            if two == ["new", "line"] || two == ["next", "line"] || two == ["new", "paragraph"] {
                while let end = out.last, end == "," || end.isWhitespace { out.removeLast() }
                out += lines ? (two[1] == "line" ? "\n" : "\n\n") : ""
                newLine = lines
                at += 2
                continue
            }
            let starts = out.isEmpty && so.isEmpty ? before.map { $0.isNewline || ".!?".contains($0) } ?? true : newLine
            out += (out.isEmpty || newLine ? "" : " ") + (starts ? words[at].prefix(1).uppercased() + words[at].dropFirst() : words[at])
            newLine = false
            at += 1
        }
        guard !out.isEmpty, out.first?.isNewline != true else { return out }
        let ahead = so.last ?? before
        return (ahead.map { $0.isWhitespace || "([{\u{201C}\u{2018}\"".contains($0) } ?? true ? "" : " ") + out
    }

    private static func thing(_ words: [String]) -> String {
        words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,;:-"))
    }

    /// How many words say that this number comes now, with what people say around it: "so one", "and then the second thing is".
    private static func mark(_ words: ArraySlice<String>, number: ClosedRange<Int>, strict: Bool) -> Int? {
        let around = words.prefix(4).prefix { leadIn.contains(letters($0)) }.count
        for skipped in Set([0, around]).sorted() {
            guard let length = bareMark(words.dropFirst(skipped), number: number, strict: strict) else { continue }
            let rest = words.dropFirst(skipped + length).prefix(2).map(letters)
            if rest.first == "is" { return skipped + length + 1 }
            return skipped + length + (rest.count == 2 && points.contains(rest[0]) && rest[1] == "is" ? 2 : 0)
        }
        return nil
    }
    private static let points: Set<String> = ["thing", "one", "item", "point", "step"]
    private static let leadIn: Set<String> = ["so", "okay", "ok", "well", "and", "then", "now", "also", "the", "my", "und", "dann", "y", "luego", "et", "puis", "en", "dan", "e", "poi", "depois"]
    /// "Two", "2.", "number two", "second", "next one".
    private static func bareMark(_ words: ArraySlice<String>, number: ClosedRange<Int>, strict: Bool) -> Int? {
        guard let first = words.first else { return nil }
        let two = words.prefix(2).map(letters)
        if two == ["next", "one"] || two == ["next", "item"] || two == ["new", "item"] { return 2 }
        if two.count == 2, ["number", "nummer", "numero", "item", "point"].contains(two[0]), self.number(two[1]).map(number.contains) == true { return 2 }
        guard !strict, self.number(first).map(number.contains) == true else { return nil }
        return 1
    }
    static func number(_ word: String) -> Int? {
        let word = letters(word)
        if let number = Int(word), (1...99).contains(number) { return number }
        for names in numbers { if let at = names.firstIndex(of: word) { return at + 1 } }
        return nil
    }
    private static let numbers = [
        ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"],
        ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"],
        ["eins", "zwei", "drei", "vier", "funf", "sechs", "sieben", "acht", "neun", "zehn"],
        ["uno", "dos", "tres", "cuatro", "cinco", "seis", "siete", "ocho", "nueve", "diez"],
        ["un", "deux", "trois", "quatre", "cinq", "six", "sept", "huit", "neuf", "dix"],
        ["een", "twee", "drie", "vier", "vijf", "zes", "zeven", "acht", "negen", "tien"]
    ]
    private static let maybeMore: Set<String> = ["new", "next", "number", "nummer", "numero", "scratch", "item"]

    private static func tokens(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init).filter { !letters($0).isEmpty || $0 == "&" } }
    static func letters(_ word: String) -> String { String(String.UnicodeScalarView(word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).unicodeScalars.filter(CharacterSet.alphanumerics.contains))) }

    /// "Um", and "the the". Only what never means anything, so that plain code can do it at once.
    static func fillers(speaking: [String]) -> Set<String> {
        let some: Set<String> = ["uh", "uhh", "uhm", "umm", "erm", "hmm", "mhm", "ahm", "ahh", "euh"]
        return speaking.contains { $0.hasPrefix("de") || $0.hasPrefix("pt") } ? some : some.union(["um", "ah"])
    }
    private static let doubled: Set<String> = ["the", "a", "an", "i", "to", "and", "we", "it", "of", "in", "my", "you", "for", "with", "on", "at", "but", "so", "this", "or"]
    static func without(_ fillers: Set<String>, _ words: [String]) -> [String] {
        var out: [String] = [], capital = false
        for word in words {
            let plain = letters(word)
            if fillers.contains(plain) {
                if word.first?.isUppercase == true { capital = true }
                if word.hasSuffix(","), out.last?.hasSuffix(",") == true { out[out.count - 1].removeLast() }
                continue
            }
            if doubled.contains(plain), out.last == word || out.last?.lowercased() == word { continue }
            out.append(capital ? word.prefix(1).uppercased() + word.dropFirst() : word)
            capital = false
        }
        return out
    }

    // MARK: - What was meant

    /// A whole sentence while it writes.
    public static func said(_ sentence: String) -> Said {
        let line = TurnTaking.words(sentence).drop { ["okay", "ok", "and", "so", "um", "uh", "oh", "alright", "please", "no", "wait", "actually"].contains($0) }.joined(separator: " ")
        if enough.contains(line) || TurnTaking.classify(sentence) == .stop || TurnTaking.dropsIt(sentence) { return .enough }
        return ["scratch that", "strike that", "delete that", "undo that", "take that back", "remove that", "borra eso", "streich das", "schrap dat", "efface ca"].contains(line) ? .takeBack : .words
    }
    private static let enough: Set<String> = [
        "that's it", "that is it", "that's all", "that is all", "that's everything", "done", "i'm done", "all done", "finished", "i'm finished", "stop writing", "stop typing", "stop dictation", "stop dictating", "end dictation", "end of dictation",
        "end of list", "end the list", "that's the list", "eso es todo", "ya esta", "listo", "das war's", "das wars", "fertig", "das ist alles", "c'est tout", "c'est bon", "dat was het", "dat is alles", "klaar", "e tutto", "basta cosi", "e tudo", "e so isso"
    ]
    /// "Scroll down", after what was written: that is for the page. A whole sentence, and only what plain code is certain of.
    public static func isCommand(_ sentence: String) -> Bool {
        if case .steps = PageCommand.parse(sentence) { return true }
        return PageCommand.target(in: sentence) != nil || TabCommand.parse(sentence) != nil
    }

    /// "... and bread. That's it." The last few words end it.
    public static func withoutEnd(_ sentence: String) -> (text: String, ends: Bool) {
        let marks = sentence.indices.filter { ".!?,;".contains(sentence[$0]) }
        for mark in marks.reversed() {
            let rest = sentence[sentence.index(after: mark)...]
            let count = TurnTaking.words(String(rest)).count
            if count == 0 { continue }
            guard count <= 4 else { break }
            if enough.contains(TurnTaking.words(String(rest)).joined(separator: " ")), !["done", "finished", "fertig", "klaar", "listo"].contains(TurnTaking.words(String(rest)).joined()) {
                return (String(sentence[..<mark]) + (sentence[mark] == "," ? "" : String(sentence[mark])), true)
            }
        }
        return (sentence, false)
    }

    /// "Write this down: ...", "type this: ...", "write a numbered list: one, milk, two, eggs", "start dictation". The owner says the very words.
    /// "Write this email to Sam" asks for something else. `whole`: a pause came after it.
    public static func start(_ text: String, whole: Bool, speaking: [String] = []) -> (look: Look, body: String)? {
        let plain = without(fillers(speaking: speaking), text.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).map(String.init)).joined(separator: " ")
        guard let head = plain.range(of: lead, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let rest = String(plain[head.upperBound...])
        for (pattern, needsMark) in starts {
            guard let found = rest.range(of: "^(?:\(pattern))", options: [.regularExpression, .caseInsensitive]) else { continue }
            var after = String(rest[found.upperBound...])
            var name = String(rest[found])
            if let shape = after.range(of: #"^\s+(?:as|in|into|like)\s+(?:a\s+)?(?:(?:numbered|number|bulleted|bullet(?:\s+point)?)\s+list|list|bullets|bullet\s+points)\b"#, options: [.regularExpression, .caseInsensitive]) {
                name += after[shape]
                after = String(after[shape.upperBound...])
            }
            let isList = name.range(of: #"\blists?\b|\bbullets?\b|\blista\b|\bliste\b|\blijst\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            let counted = name.range(of: "number|numer|nummer", options: [.regularExpression, .caseInsensitive]) != nil
            let marked = after.range(of: #"^\s*[:.,;\x{2026}\x{2014}\x{2013}-]+\s*"#, options: .regularExpression)
            let body = String(after[(marked?.upperBound ?? after.startIndex)...]).trimmingCharacters(in: .whitespaces)
            let first = tokens(body).prefix(2).map(letters)
            let numbered = first.first == "1" || first.first == "one" || first.first == "first" || first == ["number", "one"] || first == ["number", "1"]
            let look: Look = !isList ? .plain : counted || numbered ? .numbers : .bullets
            if tokens(body).isEmpty || first == ["please"] {
                // "Make a list", and nothing after it, asks for something else.
                let isVague = isList && !counted && name.range(of: #"^\w+\s+(?:me\s+)?an?\b"#, options: [.regularExpression, .caseInsensitive]) != nil && !name.lowercased().contains("bullet")
                return whole && !isVague ? (look, "") : nil
            }
            guard marked != nil || isList && numbered || !needsMark && !elsewhere.contains(first.first ?? "") else { continue }
            return (look, body)
        }
        return nil
    }
    private static let lead = #"^\s*(?:(?:hey|ok|okay|oh|um|uh|so|now|and|then|yeah|please|alright|all\s+right|can\s+you|could\s+you|would\s+you|will\s+you|i\s+want\s+you\s+to|i'd\s+like\s+you\s+to|just)\b[,.\s]*)*"#
    /// With `true` a colon or a pause has to follow, because without one it goes on to say what is wanted.
    private static let starts: [(String, Bool)] = [
        (#"(?:write|type|put|take|jot|note|get)\s+(?:all\s+(?:of\s+)?)?(?:this|that|the\s+following)\s+(?:down|out)(?:\s+for\s+me)?\b"#, false),
        (#"(?:write|type)\s+(?:down\s+)?(?:what|everything|whatever)\s+i(?:'m|\s+am)?\s+(?:say|saying|tell\s+you)\b"#, false),
        (#"(?:start\s+(?:a\s+)?dictation|start\s+dictating|take\s+(?:a\s+)?dictation|write\s+along|write\s+with\s+me)\b"#, false),
        (#"(?:write|type)\s+(?:this|the\s+following)(?:\s+(?:here|in\s+here|in\s+there|for\s+me|list))?\b"#, true),
        (#"(?:write|type|make|start|create|begin|add)\s+(?:me\s+)?(?:a|an|this)\s+(?:(?:numbered|number|bulleted|bullet(?:\s+point)?|new|quick|short)\s+)*list(?:\s+(?:here|for\s+me)\b|\s+(?:of|with|for)\s+[^:.,]{1,40}(?=:))?"#, true),
        (#"escribe\s+(?:esto|lo\s+siguiente|lo\s+que\s+digo)\b|schreib(?:e)?\s+(?:das|dies|folgendes)(?:\s+auf)?\b|[ée]cris\s+(?:ceci|cela|[çc]a)\b|schrijf\s+(?:dit|het\s+volgende)(?:\s+op)?\b|scrivi\s+(?:questo|quello\s+che\s+dico)\b|escreve?a?\s+(?:isto|isso)\b"#, true)
    ]
    /// "Write this down in my notes": where, and not what.
    private static let elsewhere: Set<String> = ["in", "on", "to", "into", "at", "for", "as", "from", "somewhere", "again", "please", "under", "below", "above", "with", "and", "when", "before", "after"]
}
