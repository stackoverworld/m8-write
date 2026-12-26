import Foundation

public enum StreamEvent: Equatable, Sendable {
    case delta(String)
    /// The whole answer so far, replacing anything received before.
    case full(String)
    /// One of several messages, whole or so far. Codex says what each is for: `commentary`, `partial_answer` or `final_answer`.
    case message(id: String, phase: String?, text: String, isWhole: Bool)
    case messageDelta(id: String, text: String)
    /// The model says the answer is complete. Text without this event must not be used.
    case done
    case failure(String)
}

public enum StreamMessage {
    public static let cutShort = "The answer was cut short. Select less text or choose another model."
    public static let filtered = "The provider blocked this answer."
    public static let interrupted = "The answer broke off before it was complete. Try again."
    /// The text itself can hold instructions, and a model that acts on them has not edited it.
    public static let usedTool = "The model started doing something else instead of editing the text. Try again or choose another engine."
}

/// `claude -p --output-format stream-json --include-partial-messages`
public enum ClaudeStream {
    /// With `--input-format stream-json`: asks a new process to get ready, which it confirms.
    public static let greeting = #"{"type":"control_request","request_id":"ready","request":{"subtype":"initialize"}}"#

    public static func isReady(line: String) -> Bool { object(line)?["type"] as? String == "control_response" }

    /// Part of a question or an answer, as opposed to news about the process itself.
    public static func isConversation(line: String) -> Bool {
        ["user", "assistant", "stream_event", "result"].contains(object(line)?["type"] as? String ?? "")
    }

    public static func message(_ text: String) -> String {
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": text], "parent_tool_use_id": NSNull()]
        return (try? JSONSerialization.data(withJSONObject: message)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    public static func parse(line: String) -> [StreamEvent] {
        guard let json = object(line) else { return brokenEvent(line) }
        switch json["type"] as? String {
        case "stream_event":
            guard let event = json["event"] as? [String: Any], event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String
            else { return [] }
            return [.delta(text)]
        case "result":
            let text = json["result"] as? String
            if json["is_error"] as? Bool == true { return [.failure(text ?? "Claude Code could not finish.")] }
            switch json["stop_reason"] as? String {
            case "max_tokens", "model_context_window_exceeded": return [.failure(StreamMessage.cutShort)]
            case "refusal": return [.failure(StreamMessage.filtered)]
            default: return text.map { [.full($0), .done] } ?? [.done]
            }
        default:
            return []
        }
    }
}

/// The person's own settings for Codex, as `codex app-server` reports them.
public enum CodexSettings {
    /// The server follows these settings. Some send requests to another address, or their content to a log collector, which nobody agreed to in M8 Write.
    public static func keepTextPrivate(_ config: [String: Any]) -> Bool {
        if let address = config["openai_base_url"], !(address is NSNull) { return false }
        if let address = config["chatgpt_base_url"] as? String, address.trimmingCharacters(in: ["/"]) != "https://chatgpt.com/backend-api" { return false }
        return !logs(config["otel"])
    }

    /// Rules a company sets for its Macs. Its hooks get every prompt, even in the isolated mode.
    public static func rulesKeepTextPrivate(_ rules: [String: Any]?) -> Bool {
        guard let rules else { return true }
        if let address = rules["chatgptBaseUrl"] as? String, address.trimmingCharacters(in: ["/"]) != "https://chatgpt.com/backend-api" { return false }
        let hasHooks = (rules["hooks"] as? [String: Any] ?? [:]).values.contains { ($0 as? [Any])?.isEmpty == false }
        return !hasHooks && !logs(rules["otel"])
    }

    /// Programs that run with a thread's prompts. No list means nobody knows.
    public static func hooksKeepTextPrivate(_ lists: [[String: Any]]?) -> Bool {
        guard let lists, !lists.isEmpty else { return false }
        return lists.allSatisfy { list in
            guard let hooks = list["hooks"] as? [[String: Any]] else { return false }
            return hooks.allSatisfy { $0["enabled"] as? Bool == false }
        }
    }

    private static func logs(_ telemetry: Any?) -> Bool {
        (telemetry as? [String: Any] ?? [:]).contains { $0.key.hasPrefix("log") && $0.value as? Bool == true }
    }
}

/// Notifications of `codex app-server` about one thread.
public enum CodexServerStream {
    public static func parse(line: String) -> [StreamEvent] {
        guard let json = object(line), let method = json["method"] as? String else { return brokenEvent(line) }
        // The server asks only for permissions and answers that a tool needs.
        guard json["id"] == nil else { return [.failure(StreamMessage.usedTool)] }
        let params = json["params"] as? [String: Any], item = params?["item"] as? [String: Any]
        switch method {
        case "item/started":
            switch item?["type"] as? String {
            case "agentMessage": return [.message(id: item?["id"] as? String ?? "", phase: item?["phase"] as? String, text: "", isWhole: false)]
            case "userMessage", "reasoning": return []
            default: return [.failure(StreamMessage.usedTool)]
            }
        case "item/agentMessage/delta":
            guard let text = params?["delta"] as? String else { return [.failure(StreamMessage.interrupted)] }
            return [.messageDelta(id: params?["itemId"] as? String ?? "", text: text)]
        case "item/completed":
            guard item?["type"] as? String == "agentMessage" else { return [] }
            guard let text = item?["text"] as? String else { return [.failure(StreamMessage.interrupted)] }
            return [.message(id: item?["id"] as? String ?? "", phase: item?["phase"] as? String, text: text, isWhole: true)]
        case "turn/completed":
            let turn = params?["turn"] as? [String: Any]
            switch turn?["status"] as? String {
            case "completed": return [.done]
            case "failed": return [.failure((turn?["error"] as? [String: Any])?["message"] as? String ?? "Codex could not finish.")]
            default: return [.failure(StreamMessage.interrupted)]
            }
        default:
            // "error" also announces retries that later succeed, so only the end of the turn is final.
            return []
        }
    }
}

/// `agy --output-format stream-json`
public enum GeminiStream {
    public static func parse(line: String) -> [StreamEvent] {
        guard let json = object(line) else { return brokenEvent(line) }
        switch json["event"] as? String {
        case "step_update":
            guard let step = json["step_update"] as? [String: Any] else { return [] }
            switch step["step_type"] as? String {
            case "agent_response": return (step["text_delta"] as? String).map { [.delta($0)] } ?? []
            case "tool": return [.failure(StreamMessage.usedTool)]
            default: return []
            }
        case "result":
            guard let result = json["result"] as? [String: Any] else { return [] }
            guard result["status"] as? String == "SUCCESS" else {
                return [.failure(result["error"] as? String ?? "Gemini could not finish.")]
            }
            return (result["response"] as? String).map { [.full($0), .done] } ?? [.done]
        default:
            return []
        }
    }

    /// Every event names the conversation the tool saves on disk.
    public static func conversation(line: String) -> UUID? {
        (object(line)?["conversation_id"] as? String).flatMap(UUID.init)
    }

    public static func message(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: ["event": "user", "message": ["content": text]])
        return String(decoding: data ?? Data(), as: UTF8.self) + "\n"
    }
}

/// `grok --output-format streaming-json`
public enum GrokStream {
    public static func parse(line: String) -> [StreamEvent] {
        guard let json = object(line) else { return brokenEvent(line) }
        switch json["type"] as? String {
        case "text": return (json["data"] as? String).map { [.delta($0)] } ?? []
        case "tool_call": return [.failure(StreamMessage.usedTool)]
        case "error": return [.failure(json["message"] as? String ?? "Grok could not finish.")]
        case "end":
            switch json["stopReason"] as? String {
            case "end_turn", "stop_sequence": return [.done]
            case "max_tokens", "model_context_window_exceeded": return [.failure(StreamMessage.cutShort)]
            case "refusal": return [.failure(StreamMessage.filtered)]
            default: return [.failure(StreamMessage.interrupted)]
            }
        default: return []
        }
    }
}

/// Server-sent events of an OpenAI-compatible `/chat/completions` stream.
public enum ChatCompletionsStream {
    public static func parse(line: String) -> [StreamEvent] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return [.done] }
        guard let json = object(payload) else { return payload.isEmpty ? [] : [.failure(StreamMessage.interrupted)] }
        if let message = errorMessage(json) { return [.failure(message)] }
        guard let choice = (json["choices"] as? [[String: Any]])?.first else { return [] }

        var events: [StreamEvent] = []
        if let text = (choice["delta"] as? [String: Any])?["content"] as? String, !text.isEmpty { events.append(.delta(text)) }
        switch (choice["finish_reason"] as? String)?.lowercased() {
        case nil: break
        case "stop", "eos", "eos_token", "end_turn", "stop_sequence": events.append(.done)
        case "length", "max_tokens", "model_length": events.append(.failure(StreamMessage.cutShort))
        case "content_filter": events.append(.failure(StreamMessage.filtered))
        default: events.append(.failure(StreamMessage.interrupted))
        }
        return events
    }

    public static func errorMessage(_ json: [String: Any]) -> String? {
        if let error = json["error"] as? [String: Any] { return error["message"] as? String ?? "The server returned an error." }
        return json["error"] as? String
    }
}

/// Server-sent events of Anthropic's `/messages` stream.
public enum AnthropicStream {
    public static func parse(line: String) -> [StreamEvent] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let json = object(payload) else { return payload.isEmpty ? [] : [.failure(StreamMessage.interrupted)] }
        switch json["type"] as? String {
        case "content_block_delta":
            guard let delta = json["delta"] as? [String: Any], let kind = delta["type"] as? String else { return [.failure(StreamMessage.interrupted)] }
            guard kind == "text_delta" else { return [] }
            return [(delta["text"] as? String).map(StreamEvent.delta) ?? .failure(StreamMessage.interrupted)]
        case "message_delta":
            switch (json["delta"] as? [String: Any])?["stop_reason"] as? String {
            case nil, "end_turn", "stop_sequence": return []
            case "max_tokens", "model_context_window_exceeded": return [.failure(StreamMessage.cutShort)]
            case "refusal": return [.failure(StreamMessage.filtered)]
            default: return [.failure(StreamMessage.interrupted)]
            }
        case "message_stop":
            return [.done]
        case "error":
            return [.failure(ChatCompletionsStream.errorMessage(json) ?? StreamMessage.interrupted)]
        case nil:
            return [.failure(StreamMessage.interrupted)]
        default:
            return []
        }
    }
}

/// Collects stream events and decides whether the answer may be used.
public struct AnswerCollector: Sendable {
    public private(set) var answer = ""
    public private(set) var failure: String?
    public private(set) var isDone = false
    private var messages: [(id: String, phase: String?, text: String, isWhole: Bool)] = []

    public init() {}

    /// Remarks are left out. A message without a phase is the answer only when nothing follows it.
    private mutating func join() -> String? {
        let parts = messages.indices.filter { messages[$0].phase.map { $0 != "commentary" } ?? ($0 == messages.count - 1) }
        let joined = parts.map { messages[$0].text }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard joined != answer else { return nil }
        answer = joined
        return answer
    }

    private mutating func update(_ id: String, _ change: (inout (id: String, phase: String?, text: String, isWhole: Bool)) -> Void) -> String? {
        if !messages.contains(where: { $0.id == id }) {
            // Messages come one after another. One that never ended was cut off, and this one is another attempt at it.
            messages.removeAll { !$0.isWhole }
            messages.append((id, nil, "", false))
        }
        change(&messages[messages.firstIndex { $0.id == id }!])
        // There is one final answer. After a lost connection Codex can write it again.
        if let last = messages.last, last.phase == "final_answer" { messages.removeAll { $0.phase == "final_answer" && $0.id != last.id } }
        return join()
    }

    /// Returns the answer so far when it changed.
    public mutating func add(_ event: StreamEvent) -> String? {
        switch event {
        case .delta(let text): answer += text; return answer
        case .full(let text): answer = text; return answer
        case .message(let id, let phase, let text, let isWhole):
            return update(id) { $0 = (id, phase ?? $0.phase, text, isWhole) }
        case .messageDelta(let id, let text):
            return update(id) { $0.text += text }
        case .done:
            isDone = true
            if messages.contains(where: { !$0.isWhole }) {
                messages.removeAll { !$0.isWhole }
                return join()
            }
        case .failure(let message): if failure == nil { failure = message }
        }
        return nil
    }
}

/// Tools may print plain notices, but a damaged event could have held part of the answer.
private func brokenEvent(_ line: String) -> [StreamEvent] {
    line.drop(while: \.isWhitespace).first == "{" ? [.failure(StreamMessage.interrupted)] : []
}

private func object(_ line: String) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
}
