import CloudglideCore
import SwiftUI

/// The places in Settings for things that are built elsewhere. A section shows as soon as its part is filled in, and not before.
@MainActor public final class SettingsRoom: ObservableObject {
    /// One request that is over.
    public struct Job: Identifiable, Equatable, Sendable {
        public let id: String
        public let request: String
        public let steps: [String]
        /// In a few words, such as "Sent" or "Stopped".
        public let result: String
        public let at: Date

        public init(id: String, request: String, steps: [String], result: String, at: Date) {
            (self.id, self.request, self.steps, self.result, self.at) = (id, request, steps, result, at)
        }
    }

    public struct Use: Equatable, Sendable {
        /// In plain words, such as "31 requests today, 4 with screenshots".
        public let line: String
        /// What the owner can choose, "No limit" too.
        public let limits: [String]
        public let limit: String

        public init(line: String, limits: [String], limit: String) { (self.line, self.limits, self.limit) = (line, limits, limit) }
    }

    /// Memory, History. The newest first.
    @Published public var jobs: [Job]?
    public var doAgain: ((Job) -> Void)?
    public var forget: ((Job) -> Void)?
    public var forgetAll: (() -> Void)?
    /// Memory, Notes: the app or site a note belongs to, or nil when it counts everywhere.
    public var notePlace: ((MemoryRecord) -> String?)?
    /// Agent, Daily limit.
    @Published public var use: Use?
    public var setLimit: ((String) -> Void)?
    /// General: puts the report on the clipboard.
    @Published public var copyReport: (() -> Void)?

    init() {}

    static func days(_ jobs: [Job], now: Date = Date(), calendar: Calendar = .current) -> [(name: String, jobs: [Job])] {
        let byDay = Dictionary(grouping: jobs) { calendar.startOfDay(for: $0.at) }
        return byDay.keys.sorted(by: >).map { day in
            let name = calendar.isDate(day, inSameDayAs: now) ? "Today"
                : calendar.date(byAdding: .day, value: -1, to: now).map { calendar.isDate(day, inSameDayAs: $0) } == true ? "Yesterday"
                : day.formatted(date: .abbreviated, time: .omitted)
            return (name, (byDay[day] ?? []).sorted { $0.at > $1.at })
        }
    }
}

/// The language the owner speaks: a click picks that one and no other. More than one, or any, makes the voice model guess.
struct LanguagesLine: View {
    @Binding var spoken: [String]
    private var line: String {
        let names = Spoken.all.filter { spoken.contains($0.code) }.map(\.name)
        return names.isEmpty ? "Any" : names.count > 2 ? "\(names.count) languages" : names.joined(separator: ", ")
    }
    @ViewBuilder private func name(_ text: String, ticked: Bool) -> some View {
        if ticked { Label(text, systemImage: "checkmark") } else { Text(verbatim: text) }
    }
    var body: some View {
        Line(title: "Language") {
            Menu {
                ForEach(Spoken.all, id: \.code) { language in
                    Button { spoken = [language.code] } label: { name(language.name, ticked: spoken.first == language.code) }
                }
                Divider()
                if let first = spoken.first {
                    Menu("Also") {
                        ForEach(Spoken.all.filter { $0.code != first }, id: \.code) { language in
                            Button { spoken = Spoken.also(language.code, spoken) } label: { name(language.name, ticked: spoken.contains(language.code)) }
                        }
                    }
                }
                Button { spoken = [] } label: { name("Any", ticked: spoken.isEmpty) }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: line).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium)).foregroundStyle(Ink.quiet)
                }
                .fixedSize()
            }
            .menuStyle(.button)
            .windowButton(.bare)
            .menuIndicator(.hidden)
            .accessibilityLabel("Language")
            .accessibilityValue(line)
        }
    }
}
