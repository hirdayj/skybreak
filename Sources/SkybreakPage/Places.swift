import CloudglideCore
import Foundation

/// Finds the address of something the owner calls by name. There is no list of names in here. The quick model knows them,
/// and what it found once is remembered on this Mac, so the second time needs no model.
public final class Places: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [String: String]
    private let save: @Sendable ([String: String]) -> Void
    static let most = 300

    public init(known: [String: String] = [:], save: @escaping @Sendable ([String: String]) -> Void = { _ in }) {
        self.known = known
        self.save = save
    }

    private static func key(_ name: String) -> String { PageRisk.words(name).joined(separator: " ") }

    public func address(of name: String) -> String? { lock.withLock { known[Self.key(name)] } }

    /// Known, and no longer name begins with it: after "Google" may come "Docs".
    public func knowsWhole(_ name: String) -> Bool {
        let key = Self.key(name)
        return lock.withLock { known[key] != nil && !known.keys.contains { $0.hasPrefix(key + " ") } }
    }

    /// Only a front page is worth keeping, and only one that really opened.
    public func learn(_ name: String, _ address: String) {
        let key = Self.key(name)
        guard !key.isEmpty, Self.frontPage(address) != nil else { return }
        let all = lock.withLock { () -> [String: String]? in
            guard known[key] != address else { return nil }
            if known.count >= Self.most, let any = known.keys.randomElement() { known[any] = nil }
            known[key] = address
            return known
        }
        if let all { save(all) }
    }

    /// A tab that was open already. Only when the site itself has that name: a title can say anything.
    public func learn(_ name: String, tab: String) {
        guard let host = URL(string: tab)?.host?.lowercased(), PageRisk.site(host).name.replacingOccurrences(of: "-", with: "") == PageRisk.words(name).joined() else { return }
        learn(name, "https://\(host)/")
    }

    public func forget(_ name: String) {
        let all = lock.withLock { () -> [String: String] in known[Self.key(name)] = nil; return known }
        save(all)
    }

    /// The address when it is a site's front page and nothing more.
    static func frontPage(_ address: String) -> String? {
        guard let whole = ActionParser.webAddress(address.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t.\"'`<>"))), let url = URL(string: whole),
              url.path.count <= 1, url.query == nil, url.fragment == nil, let host = url.host, host.count <= 60 else { return nil }
        return "https://\(host.lowercased())/"
    }

    static let system = """
    You know websites. The person names a site, a web app or a service, as heard by speech recognition, so it can be spelled wrong. \
    Answer with the address of its front page or web app, such as https://example.com/, and nothing else. Only the scheme and the host, no path. \
    If you don't know it for certain, or if it isn't something on the web, answer: unknown
    """

    /// Nil when nobody knows it. The question holds only the owner's words, so no page can have a say in the answer.
    public func find(_ name: String, with model: (any QuickModel)?, limitMs: Double = 4_000) async -> String? {
        if let known = address(of: name) { return known }
        guard let model else { return nil }
        let prompt = QuickPrompt(system: Self.system, user: "Name: \(QuickPromptBuilder.mark(name, 80))\nAddress:", continues: true)
        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                var text = ""
                do { for try await piece in model.reply(to: prompt) { text += piece; if text.contains("\n") { break } } } catch { return nil }
                return Self.frontPage(text.split(separator: "\n").first.map(String.init) ?? "")
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(limitMs * 1_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
