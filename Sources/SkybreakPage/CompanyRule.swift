/// Which company gets what the owner asks, reads and shows, one for each agent. A new one is asked about before anything goes there.
public struct CompanyRule: Codable, Equatable, Sendable {
    public struct Company: Equatable, Sendable {
        public let name: String
        /// It passes everything on to whoever made the model.
        public let passesOn: Bool

        /// Behind an agent's name, such as "goes to Google".
        public var short: String { "goes to " + name }
        public var line: String { "What you ask, page text and pictures of your screen go to \(name)" + (passesOn ? " and the maker of the model." : ".") }
    }

    private static let companies: [String: Company] = [
        "claude-subscription": Company(name: "Anthropic", passesOn: false), "anthropic-api": Company(name: "Anthropic", passesOn: false),
        "codex-subscription": Company(name: "OpenAI", passesOn: false), "openai-api": Company(name: "OpenAI", passesOn: false),
        "acp-antigravity": Company(name: "Google", passesOn: false), "gemini-api": Company(name: "Google", passesOn: false),
        "acp-cursor": Company(name: "Cursor", passesOn: true), "acp-devin": Company(name: "Cognition", passesOn: true),
        "acp-opencode": Company(name: "OpenCode", passesOn: true), "opencode-go": Company(name: "OpenCode", passesOn: true),
        "openrouter-api": Company(name: "OpenRouter", passesOn: true)
    ]

    /// An agent that isn't in the list is named itself, so nothing ever goes out unsaid.
    public static func company(of agent: String) -> Company { companies[agent] ?? Company(name: agent, passesOn: true) }

    private var agreed: [String]

    public init(agreed: [String] = []) { self.agreed = agreed }

    public func asks(about agent: String) -> Bool { !agreed.contains(Self.company(of: agent).name) }

    public mutating func agree(to agent: String) { if asks(about: agent) { agreed.append(Self.company(of: agent).name) } }
}
