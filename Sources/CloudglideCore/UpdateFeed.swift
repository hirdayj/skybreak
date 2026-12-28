import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Skybreak's own versions, read from the releases of one of its two repos. In the private one a version is the tag `build-<number>`.
/// In the public one people see only the version, such as `v0.3.0-alpha`, and the number is in a line of the text that GitHub doesn't show.
/// Nothing here is trusted by itself: `AppUpdateInstaller` only takes an app with the same signature as the running one.
public struct UpdateFeed: Sendable, Equatable {
    /// GitHub doesn't list the newest first, so all of them are read.
    public static func address(_ place: UpdatePlace) -> URL { URL(string: place.repo + "releases?per_page=100")! }

    /// GitHub writes the name of today in there, so only the number of the file is taken from it.
    private static func asset(_ url: String, _ place: UpdatePlace) -> URL? {
        guard url.range(of: #"^https://api\.github\.com/repos/hirdayj/[A-Za-z0-9._-]+/releases/assets/[0-9]{1,15}$"#, options: .regularExpression) != nil,
              let number = url.split(separator: "/").last else { return nil }
        return URL(string: place.repo + "releases/assets/" + number)
    }
    static let mostBytes = 256 * 1024 * 1024

    public let build: Int
    public let download: URL
    public let bytes: Int
    public let sha256: String
    /// What is new, for the owner to read. At most four short lines.
    public let notes: [String]

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let url: String
            let size: Int
            let digest: String?
        }
        let tag_name: String
        let draft: Bool
        let body: String?
        let assets: [Asset]
    }
    /// One entry that can't be read never hides the others.
    private struct Lenient: Decodable {
        let release: Release?
        init(from decoder: any Decoder) throws { release = try? Release(from: decoder) }
    }

    /// The newest version above the running one, or nil. Throws when this isn't a list of releases at all.
    public static func newest(in data: Data, running: Int, from place: UpdatePlace = .nightly) throws -> Self? {
        try JSONDecoder().decode([Lenient].self, from: data).compactMap(\.release).compactMap { release -> Self? in
            guard !release.draft, let build = number(release, place), build > running,
                  let asset = release.assets.first(where: { $0.name == "Skybreak.zip" }),
                  let url = Self.asset(asset.url, place),
                  (1...mostBytes).contains(asset.size), let digest = asset.digest, digest.hasPrefix("sha256:") else { return nil }
            let hash = digest.dropFirst(7).lowercased()
            guard hash.utf8.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
            return Self(build: build, download: url, bytes: asset.size, sha256: hash, notes: lines(release.body))
        }.max { $0.build < $1.build }
    }

    private static func number(_ release: Release, _ place: UpdatePlace) -> Int? {
        switch place {
        case .nightly: return release.tag_name.hasPrefix("build-") ? Int(release.tag_name.dropFirst(6)) : nil
        case .official:
            let line = (release.body ?? "").split(whereSeparator: \.isNewline).last { $0.hasPrefix("<!-- build ") && $0.hasSuffix(" -->") }
            return release.tag_name.hasPrefix("v") ? line.flatMap { Int($0.dropFirst(11).dropLast(4)) } : nil
        }
    }

    private static func lines(_ body: String?) -> [String] {
        (body ?? "").split(whereSeparator: \.isNewline).filter { $0.hasPrefix("- ") }.prefix(4).map { line in
            let words = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            return words.count > 90 ? words.prefix(89) + "\u{2026}" : String(words)
        }.filter { !$0.isEmpty }
    }

    /// GitHub sends the download on to another server. That one is told where from, but never gets the key.
    public static func onward(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, url.scheme == "https", url.user == nil, url.port == nil || url.port == 443, let host = url.host?.lowercased(),
              host == "api.github.com" || host == "github.com" || host.hasSuffix(".githubusercontent.com") else { return nil }
        var next = request
        if host != "api.github.com" { next.setValue(nil, forHTTPHeaderField: "Authorization") }
        return next
    }
}
