import Foundation

/// How a site shows its results, learned from a search that worked there. The next "look up mugs on ..." goes straight
/// to the results, on any site, without loading the front page first. There is no list of sites in here.
public final class SiteSearches: @unchecked Sendable {
    private let lock = NSLock()
    /// "shop.example": "https://www.shop.example/find?q=". Never what was searched for.
    private var known: [String: String]
    private let save: @Sendable ([String: String]) -> Void
    static let most = 300

    public init(known: [String: String] = [:], save: @escaping @Sendable ([String: String]) -> Void = { _ in }) {
        self.known = known
        self.save = save
    }

    static func key(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "+", with: " ").lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The results page without the words, or nil when the address doesn't say where they go. Everything else in the address is
    /// left out, because it can belong to this one visit.
    static func pattern(_ address: String, for query: String) -> String? {
        guard let url = URLComponents(string: address), url.scheme == "https", let host = url.host?.lowercased(), host.contains("."), host.count <= 60, url.port == nil,
              url.user == nil, url.path.count <= 60, url.path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/-_.".contains($0)) }) else { return nil }
        let wanted = plain(query)
        let hits = (url.queryItems ?? []).filter { plain($0.value ?? "") == wanted }
        // The words can be in there twice. Then the first is as good as the other.
        guard !wanted.isEmpty, let name = hits.first?.name, (1...30).contains(name.count),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }) else { return nil }
        // A long number or code in the path is one visit too.
        guard !url.path.split(separator: "/").contains(where: { $0.count > 24 || $0.filter(\.isNumber).count > 4 }) else { return nil }
        return "https://\(host)\(url.path.isEmpty ? "/" : url.path)?\(name)="
    }

    /// `address`: the page after a search. `site`: the address that was searched on.
    /// True when the address is one to learn from, also when it was known.
    @discardableResult
    public func learn(from address: String, query: String, on site: String) -> Bool {
        guard let pattern = Self.pattern(address, for: query), let from = URL(string: site)?.host, let host = URL(string: address)?.host,
              PageRisk.site(from.lowercased()).full == PageRisk.site(host.lowercased()).full else { return false }
        let all = lock.withLock { () -> [String: String]? in
            let key = Self.key(from)
            guard known[key] != pattern else { return nil }
            if known[key] == nil, known.count >= Self.most, let any = known.keys.randomElement() { known[any] = nil }
            known[key] = pattern
            return known
        }
        if let all { save(all) }
        return true
    }

    /// The results on the site with this front page, or nil when no search there has been seen.
    public func address(for query: String, on site: String) -> String? {
        guard let host = URL(string: site)?.host, let pattern = lock.withLock({ known[Self.key(host)] }) else { return nil }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        guard query.count <= 120, let words = query.addingPercentEncoding(withAllowedCharacters: allowed), !words.isEmpty else { return nil }
        return pattern + words
    }

    /// Whether the same site shows something else than the results. Another address says nothing.
    public static func leadsAway(_ address: String, from query: String, on site: String) -> Bool {
        guard let host = URL(string: address)?.host, let front = URL(string: site)?.host, key(host) == key(front) else { return false }
        return pattern(address, for: query) == nil
    }

    /// It led somewhere else. The site changed, so the next search uses its field again.
    public func forget(_ site: String) {
        guard let host = URL(string: site)?.host else { return }
        let all = lock.withLock { () -> [String: String]? in known.removeValue(forKey: Self.key(host)) == nil ? nil : known }
        if let all { save(all) }
    }
}
