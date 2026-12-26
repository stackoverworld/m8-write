import Foundation
import M8WriteCore

/// Each element is the whole raw answer so far.
nonisolated protocol WritingEngine: Sendable {
    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error>
}

nonisolated struct EngineError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

nonisolated enum EngineStatus: Equatable, Sendable {
    case ready
    case needsSetup(String)
    case unavailable(String)

    var isReady: Bool { self == .ready }
    var note: String? {
        switch self {
        case .ready: nil
        case .needsSetup(let s), .unavailable(let s): s
        }
    }
}

extension EngineID {
    var title: String {
        switch self {
        case .local: "On-Device Model"
        case .apple: "Apple Intelligence"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .grok: "Grok"
        case .server(let url): LocalServers.app(at: url)?.name ?? Provider.at(url).map { "\($0.name) API" } ?? URL(string: url)?.host() ?? url
        }
    }

    var shortTitle: String {
        switch self {
        case .local: "On-Device"
        case .apple: "Apple"
        case .claude: "Claude"
        case .codex, .gemini, .grok: title
        case .server(let url): Provider.at(url)?.name ?? title
        }
    }

    /// The exact model behind the engine, such as "Sonnet 5.6".
    var modelName: String { Settings.shared.modelName(of: self) }

    /// For engines without a logo.
    var symbol: String {
        switch self {
        case .local: "cpu"
        case .apple: "apple.intelligence"
        case .claude, .codex, .gemini, .grok: "sparkle"
        case .server(let url): ServerEngine.isLocal(url) ? "desktopcomputer" : "network"
        }
    }

    var summary: String {
        switch self {
        case .local: "An open model that runs on this Mac, even offline"
        case .apple: "The model built into macOS, for shorter texts"
        case .claude: "Uses your Claude plan"
        case .codex: "Uses your ChatGPT plan"
        case .gemini: "Uses your Google account"
        case .grok: "Uses your Grok plan"
        case .server(let url): ServerEngine.isLocal(url) ? "A server on this Mac" : Provider.at(url) == nil ? url : "Uses your API key"
        }
    }

    struct Tool {
        var command: String
        /// What a person installs and signs in to.
        var name: String
        var website: URL
    }

    /// The command-line tool that brings its own sign-in, so M8 Write needs no key.
    var tool: Tool? {
        switch self {
        case .claude: Tool(command: "claude", name: "Claude Code", website: URL(string: "https://claude.com/product/claude-code")!)
        case .codex: Tool(command: "codex", name: "Codex", website: URL(string: "https://openai.com/codex/")!)
        case .gemini: Tool(command: "agy", name: "Antigravity CLI", website: URL(string: "https://antigravity.google/cli")!)
        case .grok: Tool(command: "grok", name: "Grok CLI", website: URL(string: "https://docs.grok.com/build/overview")!)
        case .local, .apple, .server: nil
        }
    }
}
