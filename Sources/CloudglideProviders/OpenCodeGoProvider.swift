import Foundation
import CloudglideCore

/// OpenCode Go subscription API. Keep the Go route separate from metered
/// OpenCode Zen, OpenAI and the user's local ACP installation.
public final class OpenCodeGoProvider: ModelProvider, Sendable {
    public static let id = "opencode-go"
    public static let defaultModel = "kimi-k3"
    // Only JPEG-capable models served by the Go chat-completions endpoint.
    public static let visionModels = [defaultModel, "deepseek-v4.1-flash", "kimi-k3.1-pro", "glm-5.4", "minimax-m4"]
    private static let base = URL(string: "https://opencode.ai/inference/go/")!
    private let model: String
    private let key: String?
    private let sessionID = UUID().uuidString
    private let transport: Transport
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    public init(model: String = OpenCodeGoProvider.defaultModel,
                key: String? = APIKeyKeychainStore.load(account: OpenCodeGoProvider.id),
                transport: Transport? = nil) {
        // Only migrate retired choices, never silently replace an arbitrary model.
        self.model = ["kimi-k2.6", "kimi-k2.7-code"].contains(model) ? Self.defaultModel : model
        self.key = key
        self.transport = transport ?? Self.send
    }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(providerID: Self.id, displayName: "OpenCode Go", authMode: .apiKey,
            streamingAudioInput: false, streamingAudioOutput: false, streamingVideoInput: false,
            supportsImages: Self.visionModels.contains(model), supportsTools: false,
            supportsStructuredOutput: false, supportsCancellation: true,
            recommendedPipeline: .hybridProgressiveCascaded, defaultModel: model,
            availableModels: Self.visionModels, notes: "Go subscription with image input and JSON action proposals.")
    }

    public func healthCheck() async -> ProviderHealth {
        let ready = key?.isEmpty == false && capabilities.supportsImages
        return ProviderHealth(providerID: Self.id, available: ready,
                              reason: ready ? "Go key configured" : "Connect OpenCode Go in Agent settings.",
                              capabilities: capabilities)
    }

    public enum Failure: UserFacingProviderError, ModelTroubled {
        case key, subscription, limit, busy, unavailable, model, request
        public var errorDescription: String? {
            switch self {
            case .key: "OpenCode Go doesn't accept the key."
            case .subscription: "This key has no OpenCode Go subscription."
            case .limit: "OpenCode Go is used up for now. Wait for the reset, or pick another agent."
            case .busy: "OpenCode Go is busy right now. Try again in a minute."
            case .unavailable: "I can't reach OpenCode Go. Check your connection."
            case .model: "OpenCode Go doesn't have this model, or it can't see pictures. Pick another one."
            case .request: "OpenCode Go refused this. Try another model."
            }
        }
        public var trouble: ModelTrouble {
            switch self {
            case .key: .wrongKey
            case .subscription, .model: .noAccess
            case .limit: .limit
            case .busy: .busy
            case .unavailable: .lost
            case .request: .other
            }
        }
    }

    /// The public model list cannot validate a paid plan. This endpoint requires
    /// a workspace entitlement and sends neither an image nor a prompt.
    public func verifySubscription() async throws {
        let data = try await perform(request("v1/usage"))
        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = response["usage"] as? [String: Any],
              ["rolling", "weekly", "monthly"].contains(where: { name in
                  let meter = usage[name] as? [String: Any]
                  return meter?["status"] as? String != nil
              }) else { throw Failure.unavailable }
    }

    public func decide(context: TurnContext) async throws -> ModelDecision {
        try Task.checkCancellation()
        let places = DecisionPlaces.of(model: model)
        guard capabilities.supportsImages else { throw Failure.model }
        var req = try request("openai/v1/chat/completions")
        req.httpMethod = "POST"
        req.timeoutInterval = 40
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("\(sessionID)-\(context.taskID)", forHTTPHeaderField: "x-opencode-session")
        var content: [[String: Any]] = [["type": "text", "text": DecisionPrompt.buildUserPrompt(context: context, places: places)]]
        if !context.frame.jpegData.isEmpty {
            let image = "data:image/jpeg;base64," + context.frame.jpegData.base64EncodedString()
            content.append(["type": "image_url", "image_url": ["url": image]])
        }
        let messages: [[String: Any]] = [
            ["role": "system", "content": DecisionPrompt.buildSystemInstructions(places: places)],
            ["role": "user", "content": content]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": messages, "stream": false])
        let data = try await perform(req)
        try Task.checkCancellation()
        return places.placed(try OpenAICompatibleProvider.parseCompletion(data), on: context.frame)
    }

    private func request(_ path: String) throws -> URLRequest {
        guard let key, !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.key }
        var req = URLRequest(url: Self.base.appendingPathComponent(path), timeoutInterval: 12)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        req.setValue("Skybreak/\(version) (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private func perform(_ req: URLRequest) async throws -> Data {
        let result: (Data, Int)
        do { result = try await transport(req) }
        catch {
            try Task.checkCancellation()
            throw Failure.unavailable
        }
        try Task.checkCancellation()
        switch result.1 {
        case 200: return result.0
        case 401: throw Failure.key
        case 402, 403: throw Failure.subscription
        // The same number for a busy minute and for a plan that is used up.
        case 429: throw ModelTrouble.read(String(decoding: result.0.prefix(4_000), as: UTF8.self), status: 429) == .limit ? Failure.limit : Failure.busy
        case 500...599: throw Failure.unavailable
        default: throw Failure.request
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
