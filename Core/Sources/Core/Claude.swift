import Foundation

/// Builds and reads calls to the Claude API. Only the question itself is ever sent:
/// there is deliberately no way to pass memories, names or past conversations in here.
public enum Claude {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let model = "claude-opus-5-6"

    public enum Reply: Equatable, Sendable {
        case text(String)
        /// Claude paused mid-search; send the same request again with this content added.
        case paused(Data)
        case declined
    }
    public enum Failure: Error, Equatable { case badKey, busy, server(Int), unreadable }

    public static func headers(key: String) -> [String: String] {
        ["x-api-key": key, "anthropic-version": "2023-06-01", "content-type": "application/json",
         "anthropic-beta": "server-side-fallback-2026-07-01"]
    }

    public static func body(question: String, pausedContent: [Data] = []) throws -> Data {
        var messages: [[String: Any]] = [["role": "user", "content": question]]
        for data in pausedContent {
            messages.append(["role": "assistant", "content": try JSONSerialization.jsonObject(with: data)])
        }
        return try JSONSerialization.data(withJSONObject: [
            "model": model, "max_tokens": 16_000, "system": Character.onlineInstructions,
            "output_config": ["effort": "low"], "fallbacks": "default", "messages": messages,
            "tools": [["type": "web_search_20260318", "name": "web_search", "max_uses": 3]],
        ])
    }

    public static func read(_ data: Data, status: Int) throws -> Reply {
        switch status {
        case 200: break
        case 401, 403: throw Failure.badKey
        case 429, 529: throw Failure.busy
        default: throw Failure.server(status)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let content = json["content"] as? [[String: Any]]
        else { throw Failure.unreadable }
        switch json["stop_reason"] as? String {
        case "refusal": return .declined
        case "pause_turn": return .paused(try JSONSerialization.data(withJSONObject: content))
        default: break
        }
        // Text before the last search is commentary; the answer is what follows it.
        let lastTool = content.lastIndex { ($0["type"] as? String)?.contains("tool") == true } ?? -1
        let answer = content[(lastTool + 1)...].compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw Failure.unreadable }
        return .text(answer)
    }
}
