import Foundation

/// What was under the pointer when the owner began to speak. That is what "this" and "that" mean, also when the pointer has
/// moved on since. Points on the screen, measured from the top left, as Quartz does.
public struct PointedAt: Sendable, Equatable {
    public var x: Double
    public var y: Double
    /// On `MonotonicClock`.
    public var at: Double
    /// The app in front at that moment.
    public var app: String
    /// What it is there. In Chrome: the element's id and name on the page. It can hold a website's words.
    public var element: Element?

    public struct Element: Sendable, Equatable {
        /// The id in the page snapshot. Nil outside the browser.
        public var id: String?
        public var role: String
        public var name: String

        public init(id: String? = nil, role: String, name: String) {
            self.id = id
            self.role = role
            self.name = name
        }
    }

    public init(x: Double, y: Double, at: Double = MonotonicClock.nowMs(), app: String = "", element: Element? = nil) {
        self.x = x
        self.y = y
        self.at = at
        self.app = app
        self.element = element
    }

    /// "This page", "that tab", "this morning": not the thing under the pointer.
    private static let larger: Set<String> = [
        "page", "tab", "tabs", "site", "website", "window", "app", "screen", "article", "video", "document", "morning", "afternoon", "evening", "week", "month", "year", "time", "way", "is", "was"
    ]

    /// Whether the words point at something. "Click this", "what does that mean", "put it here".
    public static func isMeant(in text: String) -> Bool {
        let words = TurnTaking.words(text)
        return words.indices.contains { index in
            Spoken.pointing.contains(words[index]) && !(index + 1 < words.count && larger.contains(words[index + 1]))
        }
    }
}
