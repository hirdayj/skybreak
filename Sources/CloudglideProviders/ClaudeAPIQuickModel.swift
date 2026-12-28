import CloudglideCore
import Foundation
import SkybreakPage

/// Haiku with the owner's own Claude API key. The key stays in the Keychain and only goes to Anthropic.
/// With another `model` it is the agent's own one, for long jobs in the browser.
public struct ClaudeAPIQuickModel: QuickModel {
    public static let model = "claude-haiku-5-5"
    public let name: String
    public let firstWordLimitMs: Double
    private let model: String
    private let key: @Sendable () -> String?

    public init(model: String = Self.model, key: @escaping @Sendable () -> String? = { DirectAPI.anthropic.resolveSavedKey() }) {
        self.model = model
        self.key = key
        name = "Claude API " + (model == Self.model ? "Haiku" : model)
        firstWordLimitMs = model == Self.model ? 2_000 : 20_000
    }

    public func reply(to prompt: QuickPrompt) -> AsyncThrowingStream<String, Error> {
        QuickHTTP.stream(request: { try request(prompt, key: DirectAPIHTTP.sanitizeKey(key(), api: .anthropic)) }, text: Self.text)
    }

    package func request(_ prompt: QuickPrompt, key: String) throws -> URLRequest {
        var request = QuickHTTP.post("https://api.anthropic.com/v1/messages")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(AnthropicProvider.apiVersion, forHTTPHeaderField: "anthropic-version")
        var body: [String: Any] = [
            "model": model, "max_tokens": model == Self.model ? 2_048 : 16_384, "stream": true, "output_config": ["effort": "low"],
            "system": prompt.system, "messages": [["role": "user", "content": prompt.user]]
        ]
        // No thinking first: these are one-step requests, and the wait would be the thinking. The bigger ones can't switch it off.
        if model == Self.model { body["thinking"] = ["type": "disabled"] }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// The text in one event, if it has any.
    package static func text(_ event: [String: Any]) throws -> String? {
        switch event["type"] as? String {
        case "content_block_delta":
            let delta = event["delta"] as? [String: Any]
            return delta?["type"] as? String == "text_delta" ? delta?["text"] as? String : nil
        case "message_delta":
            // An answer that was cut off or declined must not look finished.
            let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String
            if reason == "refusal" { throw QuickModelError.refused }
            if reason == "max_tokens" { throw QuickModelError.unavailable }
            return nil
        case "error": throw QuickModelError.unavailable
        default: return nil
        }
    }
}

/// Sends a request and hands on the text of a streamed answer, piece by piece.
package enum QuickHTTP {
    static func post(_ address: String) -> URLRequest {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(DirectAPIHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func stream(
        request: @escaping @Sendable () throws -> URLRequest, text: @escaping @Sendable ([String: Any]) throws -> String?
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { out in
            let task = Task {
                do {
                    let ready: URLRequest
                    do { ready = try request() } catch { throw QuickModelError.noKey }
                    let (bytes, response) = try await DirectAPIHTTP.bytes(ready)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if !(200..<300).contains(status) {
                        // The number alone can't tell a busy minute from an empty account. The first words can.
                        var words = Data()
                        for try await byte in bytes { words.append(byte); if words.count >= 2_000 { break } }
                        throw QuickModelError.from(String(decoding: words, as: UTF8.self), status: status)
                    }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if let piece = try QuickHTTP.text(fromLine: line, with: text) { out.yield(piece) }
                    }
                    out.finish()
                } catch let error as QuickModelError {
                    out.finish(throwing: error)
                } catch {
                    out.finish(throwing: Task.isCancelled ? CancellationError() : QuickModelError.unavailable)
                }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    package static func text(fromLine line: String, with text: ([String: Any]) throws -> String?) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let body = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard body != "[DONE]", let event = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
        return try text(event)
    }
}
