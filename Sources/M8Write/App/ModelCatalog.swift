import Foundation
import M8WriteCore
import Observation

/// The models each command-line tool offers right now, with their exact versions. The tools update on their own, so M8 Write asks instead of keeping a list.
@Observable
final class ModelCatalog {
    static let shared = ModelCatalog()

    private struct Saved: Codable {
        var models: [String: [CloudModel]] = [:]
        var date = Date.distantPast
        /// Raised when a model has something new to say about itself, so that the tools are asked again at once.
        var format: Int?
        /// Models of providers that turned out to have no setting for thinking, as "engine model".
        var plain: [String]?
        static let currentFormat = 2
    }

    private var saved: Saved { didSet { Storage.save(saved, to: "models.json") } }
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    private init() {
        saved = Storage.load(Saved.self, from: "models.json") ?? Saved()
        if saved.format != Saved.currentFormat { saved.date = .distantPast }
    }

    func models(of engine: EngineID) -> [CloudModel] { saved.models[engine.rawValue] ?? [] }

    func set(_ models: [CloudModel], for engine: EngineID) {
        guard models != self.models(of: engine) else { return }
        saved.models[engine.rawValue] = models.isEmpty ? nil : models
    }

    func isPlain(_ model: String, of engine: EngineID) -> Bool { saved.plain?.contains("\(engine.rawValue) \(model)") == true }

    func notePlain(_ model: String, of engine: EngineID) {
        if !isPlain(model, of: engine) { saved.plain = (saved.plain ?? []) + ["\(engine.rawValue) \(model)"] }
    }

    func refresh(ifOlderThan age: TimeInterval) {
        guard refreshing == nil, Date.now.timeIntervalSince(saved.date) > age else { return }
        refreshing = Task {
            async let claude = CLITool.output(
                of: "claude", input: ModelList.claudeQuestion,
                arguments: [
                    "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--tools", "",
                    "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence",
                ])
            async let codex = CLITool.output(of: "codex", input: "", arguments: ["debug", "models"])
            async let gemini = CLITool.output(of: "agy", input: "", arguments: ["models"])
            async let grok = CLITool.output(of: "grok", input: "", arguments: ["models"])
            let found: [EngineID: [CloudModel]] = await [
                .claude: ModelList.claude(claude), .codex: ModelList.codex(codex),
                .gemini: ModelList.gemini(gemini), .grok: ModelList.grok(grok),
            ]
            var servers: [EngineID: [CloudModel]] = [:]
            for url in Settings.shared.servers {
                var models = (try? await ServerEngine(url: url, key: Keychain.key(for: url)).models()) ?? []
                // A server can offer a model without listing it, and then the name was typed by hand.
                if Provider.at(url) == nil, !models.isEmpty, let typed = Settings.shared.chosenModel(of: .server(url)), !models.contains(where: { $0.id == typed.id }) { models.append(typed) }
                servers[.server(url)] = models
            }
            // A tool that is signed out or offline answers with nothing, and the last known names are better than none.
            let answers = found.merging(servers) { $1 }.filter { !$0.value.isEmpty }
            var next = saved
            // One that was disconnected in the meantime must not come back.
            for (engine, models) in answers where EngineID.builtIn.contains(engine) || Settings.shared.servers.contains(engine.rawValue) { next.models[engine.rawValue] = models }
            if !answers.isEmpty { (next.date, next.format) = (.now, Saved.currentFormat) }
            saved = next
            refreshing = nil
        }
    }
}
