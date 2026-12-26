import AppKit
import M8WriteCore
import SwiftUI

/// Logos of the companies behind the models. They belong to their owners and only show whose model is at work.
enum Logo: String {
    case claude, openai, gemini, grok, gemma, qwen, ollama, lmstudio, anthropic, xai, mistral, deepseek, groq, openrouter

    private static var cache: [Logo: NSImage] = [:]

    var image: NSImage {
        if let image = Self.cache[self] { return image }
        let url = Bundle.main.url(forResource: rawValue, withExtension: "svg", subdirectory: "Logos")
        let image = url.flatMap(NSImage.init(contentsOf:)) ?? NSImage()
        image.size = CGSize(width: 16, height: 16)
        // These logos are black or white, so they follow the text colour. The others have their own colours.
        image.isTemplate = [.openai, .grok, .ollama, .lmstudio, .anthropic, .xai, .groq, .openrouter].contains(self)
        Self.cache[self] = image
        return image
    }
}

extension EngineID {
    var logo: Logo? {
        switch self {
        case .local: LocalModel.named(Settings.shared.localModel).logo
        case .claude: .claude
        case .codex: .openai
        case .gemini: .gemini
        case .grok: .grok
        case .server(let url): LocalServers.app(at: url)?.logo ?? Provider.at(url)?.logo
        case .apple: nil
        }
    }
}

extension Provider {
    var logo: Logo? {
        switch name {
        case "OpenAI": .openai
        case "Anthropic": .anthropic
        case "Google Gemini": .gemini
        case "xAI": .xai
        case "Mistral": .mistral
        case "DeepSeek": .deepseek
        case "Groq": .groq
        case "OpenRouter": .openrouter
        default: nil
        }
    }
}

struct EngineIcon: View {
    var engine: EngineID
    var size: CGFloat

    var body: some View {
        if let logo = engine.logo {
            LogoImage(logo: logo, size: size)
        } else {
            Image(systemName: engine.symbol).font(.system(size: size * 0.9)).frame(width: size, height: size)
        }
    }
}

struct LogoImage: View {
    var logo: Logo
    var size: CGFloat
    var body: some View {
        Image(nsImage: logo.image).resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}
