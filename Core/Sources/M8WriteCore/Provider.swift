import Foundation

/// A company that sells access to models by the request, with a key.
public struct Provider: Hashable, Identifiable, Sendable {
    public enum Format: Sendable { case chatCompletions, anthropic }

    public var name: String
    public var url: String
    /// Where a person creates a key.
    public var keyPage: URL
    public var keyStart: String
    /// Parts of the names of the quick models, best first. A list keeps working when a new version comes out.
    public var quickModels: [String]
    public var format = Format.chatCompletions
    /// Answers only to a valid key, for a provider that shows its models to everyone.
    public var keyCheck = "models"

    public var id: String { url }

    public static let all = [
        Provider(name: "OpenAI", url: "https://api.openai.com/v1", keyPage: URL(string: "https://platform.openai.com/api-keys")!, keyStart: "sk-", quickModels: ["luna", "mini"]),
        Provider(
            name: "Anthropic", url: "https://api.anthropic.com/v1", keyPage: URL(string: "https://platform.claude.com/settings/keys")!,
            keyStart: "sk-ant-", quickModels: ["haiku"], format: .anthropic),
        Provider(
            name: "Google Gemini", url: "https://generativelanguage.googleapis.com/v1beta/openai", keyPage: URL(string: "https://aistudio.google.com/apikey")!,
            keyStart: "AI", quickModels: ["helium", "flash"]),
        Provider(name: "xAI", url: "https://api.x.ai/v1", keyPage: URL(string: "https://console.x.ai/team/default/api-keys")!, keyStart: "xai-", quickModels: ["grok"]),
        Provider(
            name: "Mistral", url: "https://api.mistral.ai/v1", keyPage: URL(string: "https://console.mistral.ai/api-keys")!,
            keyStart: "", quickModels: ["mistral-small-latest", "mistral-small"]),
        Provider(name: "DeepSeek", url: "https://api.deepseek.com", keyPage: URL(string: "https://platform.deepseek.com/api_keys")!, keyStart: "sk-", quickModels: ["flash"]),
        Provider(name: "Groq", url: "https://api.groq.com/openai/v1", keyPage: URL(string: "https://console.groq.com/keys")!, keyStart: "gsk_", quickModels: ["gpt-oss-120b", "gpt-oss"]),
        Provider(
            name: "OpenRouter", url: "https://openrouter.ai/api/v1", keyPage: URL(string: "https://openrouter.ai/settings/keys")!,
            keyStart: "sk-or-", quickModels: ["anthropic/claude-haiku", "luna"], keyCheck: "key"),
    ]

    public static func at(_ url: String) -> Provider? { all.first { $0.url == url } }

    /// The lists of these providers do not say which models have the setting. One without it is asked again without it.
    public var efforts: [Effort] { ["Mistral", "DeepSeek"].contains(name) ? [] : Effort.allCases }

    /// Every provider has its own way of saying how long to think. A model without that setting rejects the request.
    private func thinking(_ effort: Effort) -> [String: Any] {
        switch name {
        case "Anthropic": ["output_config": ["effort": effort.rawValue]]
        case "Mistral": ["reasoning_effort": "none"]
        case "DeepSeek": ["thinking": ["type": "disabled"]]
        case "OpenRouter": ["reasoning": ["effort": effort.rawValue, "exclude": true]]
        default: ["reasoning_effort": effort.rawValue]
        }
    }

    /// `nil` stands for a server M8 Write knows nothing about.
    public static func body(for request: EngineRequest, model: String, at provider: Provider?, effort: Effort?) -> [String: Any] {
        var body: [String: Any] = ["model": model, "stream": true]
        if provider?.format == .anthropic {
            body["max_tokens"] = 32_000
            body["system"] = request.system
            body["messages"] = [["role": "user", "content": request.user]]
        } else {
            body["messages"] = [["role": "system", "content": request.system], ["role": "user", "content": request.user]]
        }
        if let effort, let provider { body.merge(provider.thinking(effort)) { $1 } }
        return body
    }
}
