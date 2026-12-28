import Foundation
import Security
import os
import CloudglideCore

/// Minimal macOS Keychain store for user-supplied API keys (never written to UserDefaults or logs).
public enum APIKeyKeychainStore {
    @TaskLocal package static var disableKeychainReads = false
    private static let service = "app.skybreak.api-keys"
    /// What was read since the app opened, so macOS asks once at most. And how often a key was asked for, for the tests.
    private static let memory = OSAllocatedUnfairLock(initialState: (keys: [String: String](), asked: 0))
    package static var timesAsked: Int { memory.withLock { $0.asked } }

    /// Looks without reading. Reading a key makes macOS ask for the Mac's password after every update, looking never does.
    public static func exists(account: String) -> Bool {
        guard !disableKeychainReads else { return false }
        return isThere(account: account)
    }

    package static func isThere(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Stands in for a key where only having one matters. Never sent anywhere.
    public static func placeholder(account: String) -> String? { exists(account: account) ? "saved" : nil }
    public static var hasOpenAIKey: Bool { resolveOpenAIKey(loadKeychain: placeholder) != nil }

    public static func save(_ key: String, account: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return false }
        memory.withLock { $0.keys[account] = nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update != errSecItemNotFound { return update == errSecSuccess }
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    public static func load(account: String) -> String? {
        let known = memory.withLock { state in
            state.asked += 1
            return state.keys[account]
        }
        guard !disableKeychainReads else { return nil }
        if let known { return known }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            return nil
        }
        memory.withLock { $0.keys[account] = value }
        return value
    }

    @discardableResult
    public static func delete(account: String) -> Bool {
        memory.withLock { $0.keys[account] = nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }

    public static func resolveOpenAIKey(loadKeychain: (String) -> String? = { APIKeyKeychainStore.load(account: $0) }) -> String? {
        if let env = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        return loadKeychain("openai-api")
    }
}

/// Model-agnostic adapter for OpenAI API, OpenRouter, Ollama, LM Studio, vLLM, or any OpenAI-compatible vision endpoint.
public final class OpenAICompatibleProvider: ModelProvider, Sendable {
    /// The first one is the default.
    public static let models = ["gpt-6.2-sol", "gpt-6.3-astra", "gpt-6-luna"]

    public let providerID: String
    public let displayName: String
    public let baseURL: URL
    private let apiKey: String?
    private let transport: DirectAPITransport
    private let isOwnTransport: Bool

    /// What went wrong, from the company's own words, which are never shown. "429" is a busy minute, an empty account or a used up plan.
    public struct Failure: UserFacingProviderError, ModelTroubled {
        public let trouble: ModelTrouble
        let agent: String
        public var errorDescription: String? { trouble.words(agent: agent) }
    }
    public let model: String
    public let isLocal: Bool

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(
            providerID: providerID,
            displayName: displayName,
            authMode: isLocal ? .localModel : .apiKey,
            streamingAudioInput: false,
            streamingAudioOutput: false,
            streamingVideoInput: false,
            supportsImages: true,
            supportsTools: true,
            supportsStructuredOutput: true,
            supportsCancellation: true,
            recommendedPipeline: .hybridProgressiveCascaded,
            defaultModel: model,
            availableModels: isLocal ? [model] : Self.models + (Self.models.contains(model) ? [] : [model]),
            notes: "OpenAI-compatible /chat/completions endpoint with inline JPEG vision."
        )
    }

    public init(
        providerID: String = "openai-compatible",
        displayName: String = "OpenAI-Compatible API",
        baseURL: URL = URL(string: "https://api.openai.com/v1")!,
        apiKey: String? = APIKeyKeychainStore.resolveOpenAIKey(),
        model: String = OpenAICompatibleProvider.models[0],
        isLocal: Bool = false,
        transport: DirectAPITransport? = nil
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.isLocal = isLocal
        self.transport = transport ?? DirectAPIHTTP.send
        isOwnTransport = transport != nil
    }

    public func healthCheck() async -> ProviderHealth {
        if !isLocal && (apiKey ?? "").isEmpty {
            return ProviderHealth(
                providerID: providerID,
                available: false,
                reason: "No API key configured (set OPENAI_API_KEY or CLOUDGLIDE_OPENAI_BASE_URL for local server)",
                capabilities: capabilities
            )
        }
        return ProviderHealth(
            providerID: providerID,
            available: true,
            reason: isLocal ? "Local OpenAI-compatible endpoint \(baseURL.absoluteString)" : "OpenAI API key configured",
            capabilities: capabilities
        )
    }

    public func decide(context: TurnContext) async throws -> ModelDecision { try await answer(context, transport: transport) }

    public func decideStreaming(context: TurnContext, onChunk: @escaping @Sendable (StreamingDecisionChunk) async -> Void) async throws -> ModelDecision {
        try await answer(context, transport: isOwnTransport ? transport : DirectAPIHTTP.pieces(.openAI, model: model, frame: context.frame, onChunk: onChunk))
    }

    private func answer(_ context: TurnContext, transport: @escaping DirectAPITransport) async throws -> ModelDecision {
        let places = DecisionPlaces.of(model: model)
        if !isLocal && (apiKey ?? "").isEmpty {
            throw Failure(trouble: .wrongKey, agent: displayName)
        }

        let endpoint = baseURL.appendingPathComponent("chat/completions")
        try Task.checkCancellation()
        var request = URLRequest(url: endpoint, timeoutInterval: 40)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }

        var content: [[String: Any]] = [["type": "text", "text": DecisionPrompt.buildUserPrompt(context: context, places: places)]]
        if !context.frame.jpegData.isEmpty {
            let dataURL = "data:image/jpeg;base64,\(context.frame.jpegData.base64EncodedString())"
            content.append(["type": "image_url", "image_url": ["url": dataURL, "detail": "high"]])
        }
        var body: [String: Any] = [
            "model": model,
            "response_format": ["type": "json_object"],
            "messages": [
                ["role": "system", "content": DecisionPrompt.buildSystemInstructions(places: places)],
                [
                    "role": "user",
                    "content": content
                ]
            ]
        ]

        // GPT-6 thinks first and refuses a temperature. Older ones and local ones know nothing else.
        if isLocal || !model.hasPrefix("gpt-6") { body["temperature"] = 0.1 } else { body["reasoning_effort"] = "low" }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let result: (Data, Int)
        do { result = try await transport(request) }
        catch {
            try Task.checkCancellation()
            throw Failure(trouble: .lost, agent: displayName)
        }
        try Task.checkCancellation()
        switch result.1 {
        case 200...299: return places.placed(try Self.parseCompletion(result.0), on: context.frame)
        default:
            let read = ModelTrouble.read(String(decoding: result.0.prefix(4_000), as: UTF8.self), status: result.1)
            throw Failure(trouble: read == .other && result.1 == 403 ? .noAccess : read, agent: displayName)
        }
    }

    static func parseCompletion(_ data: Data) throws -> ModelDecision {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw ProviderError.invalidResponse("Missing completion message")
        }
        let blocks = message["content"] as? [[String: Any]]
        let content = message["content"] as? String ?? blocks?.compactMap { block -> String? in
            guard block["type"] as? String == "text", block["thought"] as? Bool != true else { return nil }
            return block["text"] as? String
        }.joined() ?? ""
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderError.invalidResponse("Missing choices[0].message.content")
        }

        var usage: TokenUsage?
        if let u = obj["usage"] as? [String: Any] {
            usage = TokenUsage(
                inputTokens: (u["prompt_tokens"] as? Int) ?? 0,
                cachedInputTokens: 0,
                outputTokens: (u["completion_tokens"] as? Int) ?? 0,
                estimatedCostUSD: nil
            )
        }
        return try DecisionPrompt.parseDecision(from: content, usage: usage)
    }
}
