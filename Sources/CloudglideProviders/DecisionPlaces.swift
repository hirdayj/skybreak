import CloudglideCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// How a model writes where something is. Most use the picture's own pixels. Gemini counts from 0 to 1000 across and down,
/// whatever the prompt says (Google's guides for computer use and for finding things in pictures).
/// The idea is from Freefall (`commands.py`, MIT).
public enum DecisionPlaces: Sendable, Equatable {
    case pixels
    case thousand

    public static func of(model: String) -> DecisionPlaces { model.lowercased().contains("gemini") ? .thousand : .pixels }

    func rule(_ prompt: String) -> String {
        guard self == .thousand else { return prompt }
        return prompt.replacingOccurrences(
            of: "MUST be in the attached screenshot's exact pixel dimensions (0..imageWidth, 0..imageHeight), origin top-left.",
            with: "MUST go from 0 to 1000 across the attached screenshot and from 0 to 1000 down it, origin top-left, always x before y. Never pixels.")
    }

    public func placed(_ action: DesktopAction, width: Int, height: Int) -> DesktopAction {
        guard self == .thousand else { return action }
        let to = Scale(width: width, height: height)
        return DesktopAction(
            id: action.id, kind: action.kind, x: action.x.map(to.x), y: action.y.map(to.y), toX: action.toX.map(to.x), toY: action.toY.map(to.y),
            points: action.points?.map(to.point), strokes: action.strokes?.map { $0.map(to.point) }, deltaX: action.deltaX, deltaY: action.deltaY,
            text: action.text, key: action.key, modifiers: action.modifiers, appName: action.appName, durationMs: action.durationMs,
            annotation: action.annotation.map { placed($0, width: width, height: height) }, filePaths: action.filePaths, reason: action.reason)
    }

    public func placed(_ mark: ScreenAnnotation, width: Int, height: Int) -> ScreenAnnotation {
        guard self == .thousand else { return mark }
        let to = Scale(width: width, height: height)
        return ScreenAnnotation(
            id: mark.id, kind: mark.kind, rect: mark.rect.map { Rect2D(x: to.x($0.x), y: to.y($0.y), width: to.x($0.width), height: to.y($0.height)) },
            point: mark.point.map(to.point), toPoint: mark.toPoint.map(to.point), points: mark.points?.map(to.point), strokes: mark.strokes?.map { $0.map(to.point) },
            label: mark.label, colorHex: mark.colorHex, ttlSeconds: mark.ttlSeconds)
    }

    public func placed(_ decision: ModelDecision, on frame: ScreenFrame) -> ModelDecision {
        guard self == .thousand else { return decision }
        var out = decision
        out.actions = decision.actions.map { placed($0, width: frame.imageWidth, height: frame.imageHeight + frame.closeUpHeight) }
        out.annotations = decision.annotations.map { placed($0, width: frame.imageWidth, height: frame.imageHeight + frame.closeUpHeight) }
        return out
    }

    public func placed(_ chunk: StreamingDecisionChunk, on frame: ScreenFrame) -> StreamingDecisionChunk {
        switch chunk {
        case .action(let action, let index): .action(placed(action, width: frame.imageWidth, height: frame.imageHeight + frame.closeUpHeight), index: index)
        case .annotation(let mark, let index): .annotation(placed(mark, width: frame.imageWidth, height: frame.imageHeight + frame.closeUpHeight), index: index)
        default: chunk
        }
    }

    private struct Scale {
        let width: Int, height: Int
        func x(_ value: Double) -> Double { Self.on(value, width) }
        func y(_ value: Double) -> Double { Self.on(value, height) }
        func point(_ point: Point2D) -> Point2D { Point2D(x: x(point.x), y: y(point.y)) }
        private static func on(_ value: Double, _ size: Int) -> Double { value.isFinite ? min(max(0, value), 1_000) / 1_000 * Double(size) : value }
    }
}

/// An answer that arrives in pieces, put together again as if it had come at once. So one place reads both, and every step can
/// start as soon as it is written.
public struct StreamedAnswer: Sendable {
    public enum Shape: Sendable { case openAI, anthropic, gemini }

    public let shape: Shape
    public private(set) var text = ""
    /// The company said that the answer is over. Without it, the line broke in the middle.
    public private(set) var isWhole = false
    public private(set) var trouble: String?
    private var used: [String: Int] = [:]
    private var cost: Double?

    public init(_ shape: Shape) { self.shape = shape }

    /// The new words in one line of the stream.
    public mutating func take(_ line: String) -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let body = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if body == "[DONE]" { isWhole = true; return nil }
        guard let event = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
        if let error = event["error"] as? [String: Any] { trouble = error["message"] as? String ?? error["type"] as? String ?? "error" }
        var new: String?
        switch shape {
        case .openAI:
            let choice = (event["choices"] as? [[String: Any]])?.first
            new = (choice?["delta"] as? [String: Any])?["content"] as? String
            if choice?["finish_reason"] is String { isWhole = true }
            if let use = event["usage"] as? [String: Any] {
                used = ["prompt_tokens": Self.count(use["prompt_tokens"]), "completion_tokens": Self.count(use["completion_tokens"]),
                        "cached": Self.count((use["prompt_tokens_details"] as? [String: Any])?["cached_tokens"])]
                cost = (use["cost"] as? NSNumber)?.doubleValue
            }
        case .anthropic:
            switch event["type"] as? String {
            case "message_start":
                let use = (event["message"] as? [String: Any])?["usage"] as? [String: Any]
                used["input_tokens"] = Self.count(use?["input_tokens"])
                used["cache_read_input_tokens"] = Self.count(use?["cache_read_input_tokens"])
            case "content_block_delta":
                let delta = event["delta"] as? [String: Any]
                if delta?["type"] as? String == "text_delta" { new = delta?["text"] as? String }
            case "message_delta": used["output_tokens"] = Self.count((event["usage"] as? [String: Any])?["output_tokens"])
            case "message_stop": isWhole = true
            default: break
            }
        case .gemini:
            let candidate = (event["candidates"] as? [[String: Any]])?.first
            let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
            // What it thinks is never a step.
            let words = parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
            if !words.isEmpty { new = words }
            if candidate?["finishReason"] is String { isWhole = true }
            if let use = event["usageMetadata"] as? [String: Any] {
                for name in ["promptTokenCount", "cachedContentTokenCount", "candidatesTokenCount"] { used[name] = Self.count(use[name]) }
            }
        }
        if let new { text += new }
        return new
    }

    /// The whole answer, in the shape it has without streaming.
    public var data: Data {
        let whole: [String: Any]
        switch shape {
        case .openAI:
            var use: [String: Any] = ["prompt_tokens": used["prompt_tokens"] ?? 0, "completion_tokens": used["completion_tokens"] ?? 0, "prompt_tokens_details": ["cached_tokens": used["cached"] ?? 0]]
            if let cost { use["cost"] = cost }
            whole = ["choices": [["message": ["content": text]]], "usage": use]
        case .anthropic: whole = ["content": [["type": "text", "text": text]], "usage": used]
        case .gemini: whole = ["candidates": [["content": ["parts": [["text": text]]]]], "usageMetadata": used]
        }
        return (try? JSONSerialization.data(withJSONObject: whole)) ?? Data()
    }

    private static func count(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }

    /// The same request, asked for in pieces.
    public static func asked(_ request: URLRequest, _ shape: Shape) -> URLRequest {
        var request = request
        if shape == .gemini {
            if let url = request.url?.absoluteString, let new = URL(string: url.replacingOccurrences(of: ":generateContent", with: ":streamGenerateContent?alt=sse")) { request.url = new }
            return request
        }
        guard let body = request.httpBody, var fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return request }
        fields["stream"] = true
        if shape == .openAI { fields["stream_options"] = ["include_usage": true] }
        request.httpBody = try? JSONSerialization.data(withJSONObject: fields)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }
}
