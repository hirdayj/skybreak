import Foundation

/// The Mac's clipboard. For a big paste it is only borrowed: the owner gets back what was on it.
public protocol Clipboard: Sendable {
    /// Puts this on it, and remembers what was there.
    func borrow(text: String, html: String?) async
    /// Remembers what is there, before a page copies something onto it.
    func save() async
    func text() async -> String?
    /// Puts back what was there, unless the owner copied something meanwhile.
    func giveBack() async
    /// For the owner, to stay.
    func leave(text: String, html: String?) async
}

/// Rows or text, ready to be pasted: as plain text with tabs, and as a table for whatever understands one.
struct Pasteable: Sendable, Equatable {
    var text: String
    var html: String?
    var rows: Int
    /// The first and the last row, to see whether all of it arrived.
    var ends: [String]

    init?(_ input: Any?) {
        if let text = input as? String {
            let lines = text.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard let first = lines.first, let last = lines.last else { return nil }
            self.text = text
            rows = lines.count
            ends = [String(first.prefix(200)), String(last.suffix(200))]
            return
        }
        guard let table = (input as? [Any])?.compactMap({ $0 as? [String] }), !table.isEmpty else { return nil }
        // A tab or a new line inside a cell would start another cell.
        let cells = table.map { $0.map(Self.line) }
        guard cells.contains(where: { $0.contains { !$0.isEmpty } }) else { return nil }
        text = cells.map { $0.joined(separator: "\t") }.joined(separator: "\n")
        rows = cells.count
        ends = [cells[0].joined(), cells[cells.count - 1].joined()]
        if cells.contains(where: { $0.count > 1 }) {
            var table = "<meta charset=\"utf-8\"><table>"
            for row in cells { table += "<tr>" + row.map { "<td>\(Self.plain($0))</td>" }.joined() + "</tr>" }
            html = table + "</table>"
        }
    }

    private static func line(_ cell: String) -> String { cell.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// "1,240 rows"
    static func count(_ number: Int, _ thing: String = "row") -> String {
        var digits = String(number), out = ""
        while digits.count > 3 { out = "," + digits.suffix(3) + out; digits.removeLast(3) }
        return digits + out + " " + thing + (number == 1 ? "" : "s")
    }
}

/// Where pasted things would go.
public struct PasteSpot: Codable, Sendable, Equatable {
    /// "line" (a field for one line), "text", "editor", or "drawn" (the page paints its text itself).
    public var kind: String
    /// Stable within the document, even when focusing the editor changes the snapshot.
    public var editor: String?
    /// There is text in the last line already.
    public var newLine: Bool?
    public init(kind: String, newLine: Bool? = nil) {
        self.kind = kind
        self.newLine = newLine
    }
}

/// What was there after a paste.
public struct Pasted: Codable, Sendable, Equatable {
    /// The page draws its own text, so nobody can count in it.
    public var unseen: Bool?
    public var changed: Bool?
    public var lines: Int?
    public var rows: Int?
    /// The first and the last row are there.
    public var ends: Bool?
    public init(unseen: Bool? = nil, changed: Bool? = nil, lines: Int? = nil, rows: Int? = nil, ends: Bool? = nil) {
        self.unseen = unseen
        self.changed = changed
        self.lines = lines
        self.rows = rows
        self.ends = ends
    }
}
