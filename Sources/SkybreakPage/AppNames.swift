import CloudglideCore
import Foundation

/// The apps on this Mac by the names people say, so that "open Slack" can begin at the first short pause.
public struct AppNames: Sendable, Equatable {
    private let names: Set<String>
    /// "Open Word" is Microsoft Word.
    private static let makers = ["microsoft ", "google ", "adobe ", "apple "]

    public init(_ apps: [String] = []) {
        var names: Set<String> = []
        for app in apps {
            let name = PageRisk.words(app).joined(separator: " ")
            guard !name.isEmpty else { continue }
            names.insert(name)
            for maker in Self.makers where name.hasPrefix(maker) { names.insert(String(name.dropFirst(maker.count))) }
        }
        self.names = names
    }

    public var isEmpty: Bool { names.isEmpty }

    /// An app has that name and no longer one begins with it, so nothing more has to be said.
    public func knowsWhole(_ name: String) -> Bool { names.contains(name) && !names.contains { $0.hasPrefix(name + " ") } }
}
