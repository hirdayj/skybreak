import Foundation

/// Sums of money as they are written on a page or in an app. Only read, never worked out.
public enum MoneyWords {
    private static let signs = "$€£¥₹₩₽₺₫฿₴₦₱₪"
    private static let codes = "usd|eur|gbp|chf|jpy|cny|inr|krw|rub|try|brl|cad|aud|nzd|sek|nok|dkk|pln|czk|huf|mxn|sgd|hkd|zar|aed|sar|egp|vnd|thb|idr|php|ils|uah"
    private static let pattern = "(?:(?:[A-Z]{1,3})?[\(signs)]\\s?\\d[\\d.,\\x{00A0}\\x{202F}' ]*\\d|(?:[A-Z]{1,3})?[\(signs)]\\s?\\d|\\d[\\d.,\\x{00A0}\\x{202F}' ]*\\s?[\(signs)]|(?i:\\b(?:\(codes)))\\s?\\d[\\d.,]*|\\d[\\d.,]*\\s?(?i:(?:\(codes))\\b))"

    /// All of them, in the order they are written.
    public static func amounts(in text: String) -> [String] {
        guard let finder = try? NSRegularExpression(pattern: pattern) else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        return finder.matches(in: text, range: whole).compactMap { Range($0.range, in: text).map { String(text[$0]).trimmingCharacters(in: CharacterSet(charactersIn: " .,'")) } }
    }

    /// The one that will be paid: on the button itself, else next to the word "total", else the only one there is. Nil rather than a guess.
    public static func amount(in places: [String]) -> String? {
        for (nr, place) in places.enumerated() {
            if nr == 0, let first = amounts(in: place).first { return first }
            let lines = place.split(whereSeparator: \.isNewline).map(String.init)
            for word in ["order total", "grand total", "total to pay", "amount due", "to pay", "gesamtsumme", "gesamt", "total a pagar", "totale", "total", "summe"] {
                for (at, line) in lines.enumerated().reversed() {
                    let low = line.lowercased()
                    guard let found = low.range(of: word), !low.contains("sub" + word) else { continue }
                    let after = String(low[found.upperBound...])
                    if let sum = amounts(in: line).last, !amounts(in: after).isEmpty { return sum }
                    if amounts(in: line).isEmpty, at + 1 < lines.count, let next = amounts(in: lines[at + 1]).first { return next }
                }
            }
            let all = Set(amounts(in: place))
            if all.count == 1 { return all.first }
        }
        return nil
    }
}
