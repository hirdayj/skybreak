import Foundation
import SkybreakPage

/// Qwen on Cerebras, with the owner's own key. The key stays in the Keychain and only goes to Cerebras.
public struct CerebrasQuickModel: QuickModel {
    public static let model = "qwen-3.8-27b"
    public static let account = "cerebras-api"
    public let name = "Cerebras Qwen"
    private let key: @Sendable () -> String?

    public init(key: @escaping @Sendable () -> String? = { APIKeyKeychainStore.load(account: Self.account) }) { self.key = key }

    public func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        QuickHTTP.stream(request: {
            guard let key = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
                  key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw QuickModelError.noKey }
            return try Self.request(prompt, key: key)
        }, text: Self.text)
    }

    static func request(_ prompt: QuickPrompt, key: String) throws -> URLRequest {
        var request = QuickHTTP.post("https://api.cerebras.ai/v1/chat/completions")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "stream": true, "max_completion_tokens": 1_024, "temperature": 0, "reasoning_effort": "none",
            "messages": [["role": "system", "content": prompt.system], ["role": "user", "content": prompt.user]]
        ])
        return request
    }

    package static func text(_ event: [String: Any]) throws -> String? {
        if event["error"] != nil { throw QuickModelError.unavailable }
        guard let choice = (event["choices"] as? [[String: Any]])?.first else { return nil }
        // An answer that was cut off must not look finished.
        if choice["finish_reason"] as? String == "length" { throw QuickModelError.unavailable }
        if choice["finish_reason"] as? String == "content_filter" { throw QuickModelError.refused }
        let text = (choice["delta"] as? [String: Any])?["content"] as? String
        return text?.isEmpty == false ? text : nil
    }
}
