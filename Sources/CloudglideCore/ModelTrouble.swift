import Foundation

/// What went wrong with a model, in one list for all of them. The same words on screen, and the same rule for one more try.
public enum ModelTrouble: String, Sendable, Codable, CaseIterable {
    /// Too many people at once. Gone in a moment.
    case busy
    /// No answer, or the line broke.
    case lost
    /// It answered with something that makes no sense.
    case unreadable
    /// The plan's hours or days are used up.
    case limit
    /// The money on the key is gone.
    case noCredit
    case signedOut
    case wrongKey
    /// This account can't use that model.
    case noAccess
    case tooLong
    /// The model won't do it.
    case refused
    /// The program isn't on this Mac.
    case missing
    case other

    /// Worth one more try right away. The others fail the same way again.
    public var passes: Bool { [.busy, .lost, .unreadable].contains(self) }

    /// It was about that one request. The next one can be fine.
    public var isAboutTheRequest: Bool { [.refused, .tooLong].contains(self) }

    /// What happened, and what to do about it.
    public func words(agent: String) -> String {
        let agent = agent.isEmpty ? "The model" : agent
        switch self {
        case .busy: return "\(agent) is busy right now. Try again in a minute."
        case .lost: return "\(agent) didn't answer. Check your internet, then try again."
        case .unreadable: return "\(agent) gave an answer I couldn't read. Try again, or choose another model in Settings."
        case .limit: return "\(agent) is used up for now. Wait for the reset, or choose another agent in Settings."
        case .noCredit: return "There is no credit left for \(agent). Add some with the company, or choose another agent in Settings."
        case .signedOut: return "\(agent) isn't signed in any more. Sign in again in Settings."
        case .wrongKey: return "The key for \(agent) doesn't work. Paste a new one in Settings."
        case .noAccess: return "Your account can't use this model. Choose another one in Settings."
        case .tooLong: return "That was too much at once for \(agent). Try a smaller part of it."
        case .refused: return "\(agent) won't do that."
        case .missing: return "\(agent) isn't on this Mac any more. Set it up again in Settings."
        case .other: return "Something went wrong with \(agent). Try again. If it stays, copy a report in Settings."
        }
    }

    public static func of(_ error: any Error) -> ModelTrouble {
        if let known = error as? any ModelTroubled { return known.trouble }
        let bridged = error as NSError
        if bridged.domain == NSURLErrorDomain { return .lost }
        return read(error.localizedDescription)
    }

    /// From an answer's number and its words. The words win, because "429" is used for a busy minute and for an empty account.
    public static func read(_ text: String, status: Int = 0) -> ModelTrouble {
        let text = text.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("insufficient_quota", "credit balance", "no credit", "out of credit", "insufficient credit", "billing_hard_limit", "exceeded your current quota", "payment required", "billing details") || status == 402 { return .noCredit }
        if has("not logged in", "please run /login", "log in again", "login required", "not signed in", "sign in again", "token expired", "expired token", "refresh token", "authentication_error", "oauth") { return .signedOut }
        if has("invalid api key", "invalid x-api-key", "incorrect api key", "api key not valid", "invalid_api_key", "missing credentials") || status == 401 { return .wrongKey }
        if has("usage limit", "weekly limit", "5-hour limit", "hit your limit", "out of usage", "limit will reset") || has("limit reached") && !has("rate limit", "rate_limit") { return .limit }
        if has("model_not_found", "does not exist", "not supported when using", "do not have access", "not available for your", "model is not supported", "permission_error", "unknown model") || status == 403 || status == 404 { return .noAccess }
        if has("context length", "context_length", "too long", "prompt is too", "too large", "maximum context") || status == 413 { return .tooLong }
        if has("binary not found", "no such file", "not installed", "command not found") { return .missing }
        if has("overloaded", "rate limit", "rate_limit", "too many requests", "at capacity", "try again later", "temporarily", "server is busy") || [429, 503, 529].contains(status) { return .busy }
        if has("timed out", "timeout", "disconnected", "connection", "offline", "network", "stream closed", "unavailable", "stdin closed", "broken pipe", "reset by peer") || (500...599).contains(status) { return .lost }
        if has("invalid model response", "missing completion", "missing choices", "not valid json", "no json", "valid utf-8", "unreadable") { return .unreadable }
        if has("content policy", "content_policy", "safety system", "refus", "declined by") { return .refused }
        return .other
    }
}

/// An error that knows what it is.
public protocol ModelTroubled: Error { var trouble: ModelTrouble { get } }
