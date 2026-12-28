/// Where a copy of Skybreak gets its new versions. It is written into the app when it is built, and stays.
public enum UpdatePlace: Sendable, Equatable {
    /// The owner's own copy, from the private repo, with a key.
    case nightly
    /// Everybody else's, from the public repo, which has only finished versions. It never asks for a key.
    case official

    public init(info: [String: Any]?) { self = info?["SkybreakOfficial"] as? String == "1" ? .official : .nightly }

    public var asksForKey: Bool { self == .nightly }

    /// By its number, because that stays when the repo gets another name.
    public var repo: String {
        switch self {
        case .nightly: "https://api.github.com/repositories/1509679109/"
        case .official: "https://api.github.com/repositories/1514612505/"
        }
    }
}
