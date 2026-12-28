import Foundation
import SkybreakPage

/// The quick model of the company whose key the owner added. The key stays in the Keychain and only goes to that company.
/// With another `model` it is that company's big one, for long jobs: it reads pages as text, without a screenshot.
public struct KeyQuickModel: QuickModel {
    public enum Service: String, CaseIterable, Sendable {
        case openAI, gemini, openRouter, openCodeGo

        public var model: String {
            switch self {
            case .openAI: "gpt-6-luna"
            case .gemini: "gemini-helium"
            case .openRouter: "anthropic/claude-haiku-5.5"
            case .openCodeGo: "deepseek-v4.1-flash"
            }
        }

        var address: String {
            switch self {
            case .openAI: "https://api.openai.com/v1/chat/completions"
            case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
            case .openRouter: "https://openrouter.ai/api/v1/chat/completions"
            case .openCodeGo: "https://opencode.ai/inference/go/openai/v1/chat/completions"
            }
        }

        var title: String {
            switch self {
            case .openAI: "OpenAI"
            case .gemini: "Gemini"
            case .openRouter: "OpenRouter"
            case .openCodeGo: "OpenCode Go"
            }
        }

        /// Whether there is one, without reading it.
        public var hasKey: Bool {
            switch self {
            case .openAI: APIKeyKeychainStore.hasOpenAIKey
            case .gemini: DirectAPI.gemini.hasSavedKey
            case .openRouter: DirectAPI.openRouter.hasSavedKey
            case .openCodeGo: APIKeyKeychainStore.exists(account: OpenCodeGoProvider.id)
            }
        }

        public func key() -> String? {
            switch self {
            case .openAI: APIKeyKeychainStore.resolveOpenAIKey()
            case .gemini: DirectAPI.gemini.resolveSavedKey()
            case .openRouter: DirectAPI.openRouter.resolveSavedKey()
            case .openCodeGo: APIKeyKeychainStore.load(account: OpenCodeGoProvider.id)
            }
        }
    }

    public let service: Service
    public let model: String
    public var name: String { service.title + " " + (model.split(separator: "/").last.map(String.init) ?? model) }
    public var firstWordLimitMs: Double { isQuick ? 4_000 : 20_000 }
    private let key: @Sendable () -> String?
    /// For tests: a stand-in on this Mac.
    private let address: String
    private var isQuick: Bool { model == service.model }

    public init(_ service: Service, model: String? = nil, key: (@Sendable () -> String?)? = nil) {
        self.service = service
        self.model = model ?? service.model
        self.key = key ?? { service.key() }
        address = service.address
    }
    package init(_ service: Service, standIn address: String) {
        self.service = service
        model = service.model
        key = { "made-up" }
        self.address = address
    }

    public func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        QuickHTTP.stream(request: {
            guard let key = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
                  key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw QuickModelError.noKey }
            return try request(prompt, key: key)
        }, text: CerebrasQuickModel.text)
    }

    package func request(_ prompt: QuickPrompt, key: String) throws -> URLRequest {
        var request = QuickHTTP.post(address)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "model": model, "stream": true,
            "messages": [["role": "system", "content": prompt.system], ["role": "user", "content": prompt.user]]
        ]
        // As little thinking as each one allows: the wait would be the thinking. What it thinks counts as written, so there is room for it.
        let most = isQuick ? 4_096 : 16_384
        switch service {
        case .openAI:
            // Luna without any thinking got nothing done in a public test, see docs/research.md.
            body["reasoning_effort"] = "low"
            body["max_completion_tokens"] = most
        case .gemini:
            // Only Helium knows "minimal". The others answer it with an error.
            body["reasoning_effort"] = isQuick ? "minimal" : "low"
            body["max_tokens"] = most
        case .openRouter:
            body["reasoning"] = ["effort": isQuick ? "none" : "low"]
            body["max_tokens"] = most
        case .openCodeGo:
            body["max_tokens"] = most
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}
