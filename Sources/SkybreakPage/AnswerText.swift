import Foundation

/// An answer as models write it: headings, lists, code and plain sentences, cut into parts that can be drawn.
/// It only looks at how the text is written, never at what it says.
public struct AnswerText: Sendable {
    public enum Block: Equatable, Sendable {
        case heading(String)
        case text(String)
        /// `mark` is a bullet or the number, `depth` how far it is moved in.
        case item(mark: String, text: String, depth: Int)
        case code(String)
    }

    /// What fits into the island: ten lines of about 46 letters.
    public static let mostLetters = 420, mostLines = 10, lettersInLine = 46

    /// Too much for the island, so it gets a card that stays until it is closed.
    public static func isLong(_ text: String) -> Bool {
        let text = short(text)
        guard text.count <= mostLetters else { return true }
        let lines = text.components(separatedBy: "\n").reduce(0) { $0 + max(1, ($1.count + lettersInLine - 1) / lettersInLine) }
        return lines > mostLines
    }

    /// The same words for a place without headings and lists, such as the island and VoiceOver.
    public static func short(_ text: String) -> String {
        blocks(text).map { block in
            switch block {
            case .heading(let words), .text(let words): plain(words)
            case .item(let mark, let words, _): mark + " " + plain(words)
            case .code(let words): words
            }
        }
        .joined(separator: "\n")
    }

    public static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = [], sentence: [String] = [], code: [String]?
        func endSentence() {
            guard !sentence.isEmpty else { return }
            blocks.append(.text(sentence.joined(separator: "\n")))
            sentence = []
        }
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let done = code {
                    if !done.isEmpty { blocks.append(.code(done.joined(separator: "\n"))) }
                    code = nil
                } else {
                    endSentence()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(raw)
                continue
            }
            if line.isEmpty || isRule(line) {
                endSentence()
            } else if let words = heading(line) {
                endSentence()
                blocks.append(.heading(words))
            } else if let (mark, words) = item(line) {
                endSentence()
                let spaces = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                blocks.append(.item(mark: mark, text: words, depth: min(3, spaces / 2)))
            } else {
                sentence.append(line)
            }
        }
        // Cut off in the middle of code: what is there still shows.
        if let code, !code.isEmpty { blocks.append(.code(code.joined(separator: "\n"))) }
        endSentence()
        return blocks
    }

    /// Links show where they go, because the words on a link can say anything.
    public static func openLinks(_ text: String) -> String {
        var rest = Substring(text), out = ""
        while let start = rest.firstIndex(of: "[") {
            guard let middle = rest[start...].range(of: "]("), let end = rest[middle.upperBound...].firstIndex(of: ")") else { break }
            let words = String(rest[rest.index(after: start)..<middle.lowerBound]), address = String(rest[middle.upperBound..<end])
            guard !words.contains("["), address.contains("://") else {
                // Not a link after all. Go on behind the bracket.
                out += rest[...start]
                rest = rest[rest.index(after: start)...]
                continue
            }
            out += rest[..<start]
            let place = URL(string: address)?.host ?? address
            out += words == address || words.contains(place) ? words : "\(words) (\(place))"
            rest = rest[rest.index(after: end)...]
        }
        return out + rest
    }

    /// Without the signs for bold and code.
    static func plain(_ text: String) -> String {
        openLinks(text).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: "")
    }

    private static func isRule(_ line: String) -> Bool {
        line.count >= 3 && ["-", "*", "_"].contains { mark in line.allSatisfy { String($0) == mark } }
    }

    private static func heading(_ line: String) -> String? {
        let signs = line.prefix { $0 == "#" }.count
        guard (1...6).contains(signs), line.dropFirst(signs).first == " " else { return nil }
        let words = line.dropFirst(signs).trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        return words.isEmpty ? nil : plain(words)
    }

    private static func item(_ line: String) -> (String, String)? {
        for sign in ["- ", "* ", "+ ", "\u{2022} "] where line.hasPrefix(sign) {
            let words = line.dropFirst(sign.count).trimmingCharacters(in: .whitespaces)
            return words.isEmpty ? nil : ("\u{2022}", words)
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        let words = rest.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : (String(digits) + ".", words)
    }
}
