import Foundation
import M8WriteCore
import NaturalLanguage
import Observation

/// Values live in memory for SwiftUI and are written through to UserDefaults.
@Observable
final class Settings {
    static let shared = Settings()

    var engine: EngineID { didSet { save(engine.rawValue, "engine") } }
    /// Models picked by hand, by engine. The others follow the recommendation, so they move to newer versions on their own.
    private var chosenModels: [String: String] { didSet { save(chosenModels, "chosenModels") } }
    /// How long models think, where that was set by hand, by engine and model.
    private var chosenEfforts: [String: String] { didSet { save(chosenEfforts, "chosenEfforts") } }
    /// Codex answers sooner and takes more of the plan's allowance for it.
    var usesFastMode: Bool { didSet { save(usesFastMode, "usesFastMode") } }
    var translateInto: String {
        didSet {
            save(translateInto, "translateInto")
            if translateInto == translateOtherwise, translateInto != oldValue { translateOtherwise = oldValue }
        }
    }
    /// Used when the text is already in the first language.
    var translateOtherwise: String {
        didSet {
            save(translateOtherwise, "translateOtherwise")
            if translateOtherwise == translateInto, translateOtherwise != oldValue { translateInto = oldValue }
        }
    }
    var localModel: String { didSet { save(localModel, "localModel") } }
    /// Addresses of the providers and servers a person has connected, in that order. The keys are in the Keychain.
    private(set) var servers: [String] { didSet { save(servers, "servers") } }
    var paletteHotkey: Hotkey? { didSet { saveJSON(paletteHotkey, "paletteHotkey") } }
    /// `nil` turns the double tap off.
    var tapKey: TapKey? { didSet { save(tapKey?.rawValue ?? "", "tapKey") } }
    var personalContext: String { didSet { save(personalContext, "personalContext") } }
    var keepsHistory: Bool { didSet { save(keepsHistory, "keepsHistory") } }
    var showsChanges: Bool { didSet { save(showsChanges, "showsChanges") } }
    var keepsFormatting: Bool { didSet { save(keepsFormatting, "keepsFormatting") } }
    /// Whether written requests also see the window in front. Off until the person turns it on, because the text of the window goes to the model.
    var usesScreen: Bool { didSet { save(usesScreen, "usesScreen") } }
    var opensNearSelection: Bool { didSet { save(opensNearSelection, "opensNearSelection") } }
    /// The model that was last picked by hand for a comparison.
    var rival: Rival? { didSet { saveJSON(rival, "rival") } }
    var finishedOnboarding: Bool { didSet { save(finishedOnboarding, "finishedOnboarding") } }

    @ObservationIgnored private let defaults = UserDefaults.standard

    private init() {
        let d = UserDefaults.standard
        let downloaded = LocalModel.all.filter { $0.directory != nil }, wanted = d.string(forKey: "localModel")
        localModel = downloaded.first { $0.id == wanted }?.id ?? downloaded.first?.id ?? wanted ?? LocalModel.recommended.id
        // A tool that is already signed in works at once. The on-device model needs a download first.
        engine = d.string(forKey: "engine").flatMap(EngineID.init)
            ?? EngineID.builtIn.first { $0.tool.flatMap { CLITool.find($0.command) } != nil }
            ?? (AppleEngine.status.isReady && downloaded.isEmpty ? .apple : .local)
        chosenModels = d.dictionary(forKey: "chosenModels") as? [String: String]
            ?? d.string(forKey: "claudeModel").map { [EngineID.claude.rawValue: $0] } ?? [:]
        chosenEfforts = d.dictionary(forKey: "chosenEfforts") as? [String: String] ?? [:]
        usesFastMode = d.bool(forKey: "usesFastMode")
        let pair = Language.defaultPair(preferred: Locale.preferredLanguages)
        let into = d.string(forKey: "translateInto") ?? pair.0.id
        translateInto = into
        let otherwise = d.string(forKey: "translateOtherwise") ?? pair.1.id
        // One stored language and a changed system language can meet.
        translateOtherwise = otherwise != into ? otherwise : [pair.0.id, pair.1.id].first { $0 != otherwise }!
        servers = d.stringArray(forKey: "servers") ?? []
        if let data = d.data(forKey: "paletteHotkey") {
            paletteHotkey = try? JSONDecoder().decode(Hotkey?.self, from: data)
        } else {
            paletteHotkey = Hotkey(keyCode: 15, modifiers: [.control, .option])
        }
        tapKey = d.string(forKey: "tapKey").map(TapKey.init) ?? (TapKey.control.startsDictation ? nil : .control)
        personalContext = d.string(forKey: "personalContext") ?? ""
        keepsHistory = d.object(forKey: "keepsHistory") as? Bool ?? true
        showsChanges = d.object(forKey: "showsChanges") as? Bool ?? true
        keepsFormatting = d.object(forKey: "keepsFormatting") as? Bool ?? true
        usesScreen = d.bool(forKey: "usesScreen")
        opensNearSelection = d.object(forKey: "opensNearSelection") as? Bool ?? true
        rival = d.data(forKey: "rival").flatMap { try? JSONDecoder().decode(Rival.self, from: $0) }
        finishedOnboarding = d.bool(forKey: "finishedOnboarding")
        // The suggested engine stays, even if a tool that would be suggested first is installed later. It could send the text elsewhere.
        save(engine.rawValue, "engine")
        save(tapKey?.rawValue ?? "", "tapKey")
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
    private func saveJSON<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    /// Without a model, the one chosen in Settings answers.
    func makeEngine(_ id: EngineID, model: String? = nil) -> any WritingEngine {
        let model = model ?? cloudModel(of: id)?.id, effort = effort(of: id, model: model)
        return switch id {
        case .local: LocalEngine(model: .named(model ?? localModel))
        case .apple: AppleEngine()
        case .claude: ClaudeEngine(model: model ?? "sonnet", effort: effort)
        case .codex: CodexEngine(model: model, effort: effort ?? .low, isFast: usesFastMode && offer(of: id, model: model)?.hasFastMode == true)
        case .gemini: GeminiEngine(model: model.map { id in effort.map { ModelList.gemini(id, at: $0) } ?? id })
        case .grok: GrokEngine(model: model)
        case .server(let url): ServerEngine(url: url, model: model ?? "", key: Keychain.key(for: url), effort: model.map { ModelCatalog.shared.isPlain($0, of: id) } == true ? nil : effort ?? .low)
        }
    }

    /// Everything that can be picked right now: what is installed, connected or running.
    var choices: [EngineID] {
        let builtIn = EngineID.builtIn.filter {
            if case .unavailable = status(of: $0) { return false }
            return true
        }
        let running = LocalServers.shared.found.map { EngineID.server($0.url) }.filter { !servers.contains($0.rawValue) }
        let all = builtIn + running + servers.map(EngineID.server)
        return all.contains(engine) ? all : all + [engine]
    }

    func connect(_ url: String, key: String, models: [CloudModel], model: String?) throws {
        try Keychain.set(key, for: url)
        ModelCatalog.shared.set(models, for: .server(url))
        // A new key for a connected provider changes nothing else. The form asks for a model only on other servers.
        let isNew = !servers.contains(url)
        if isNew || Provider.at(url) == nil { chosenModels[url] = model }
        guard isNew else { return }
        servers.append(url)
        engine = .server(url)
    }

    func disconnect(_ url: String, next: EngineID) throws {
        try Keychain.set("", for: url)
        servers.removeAll { $0 == url }
        chosenModels[url] = nil
        chosenEfforts = chosenEfforts.filter { !$0.key.hasPrefix("\(url) ") }
        ModelCatalog.shared.set([], for: .server(url))
        let store = CommandStore.shared
        for index in store.commands.indices where store.commands[index].engine == .server(url) { store.commands[index].engine = nil }
        if engine == .server(url) { handOver(to: next) }
    }

    /// The person agreed to this engine. If it has stopped in the meantime, nothing else may get the text unasked.
    func handOver(to next: EngineID) { engine = status(of: next).isReady ? next : .local }

    /// What takes over when an engine is removed. A text that stayed on this Mac goes on staying here if it can.
    func successor(of id: EngineID) -> EngineID {
        let ready = choices.filter { $0 != id && status(of: $0).isReady }
        let close = destination(of: id) == .cloud ? nil : ready.first { destination(of: $0) == .thisMac } ?? ready.first { destination(of: $0) == .localServer }
        return close ?? ready.first ?? .local
    }

    /// Said before an engine is removed, because the next one may send the text somewhere else.
    func succession(of id: EngineID, next: EngineID) -> String {
        let next = engine == id ? next : engine
        guard next != id, status(of: next).isReady, engine == id || CommandStore.shared.commands.contains(where: { $0.engine == id }) else { return "" }
        return " \(next.title) takes over. \(destination(of: next).explanation)."
    }

    /// The model picked by hand, or `nil` for the recommended one. A model that has since been retired counts as not picked, or every request would fail.
    func chosenModel(of id: EngineID) -> CloudModel? {
        guard let chosen = chosenModels[id.rawValue] else { return nil }
        let models = ModelCatalog.shared.models(of: id)
        // Before the first list arrives, the choice still counts. On a server of one's own it always does: the next model there may send the text to the cloud.
        let isOwnServer = if case .server(let url) = id { Provider.at(url) == nil } else { false }
        return models.isEmpty || isOwnServer && !models.contains { $0.id == chosen } ? CloudModel(id: chosen, name: EngineID.builtIn.contains(id) ? chosen.capitalized : chosen, detail: "") : models.first { $0.id == chosen }
    }

    func choose(_ model: String?, for id: EngineID) { chosenModels[id.rawValue] = model }

    func cloudModel(of id: EngineID) -> CloudModel? {
        chosenModel(of: id) ?? ModelList.recommended(for: id, in: ModelCatalog.shared.models(of: id))
    }

    private func offer(of id: EngineID, model: String?) -> CloudModel? {
        guard let model else { return cloudModel(of: id) }
        return ModelCatalog.shared.models(of: id).first { $0.id == model }
    }

    /// `nil` when the model has no such setting.
    func effort(of id: EngineID, model: String? = nil) -> Effort? {
        guard let offer = offer(of: id, model: model), let levels = offer.efforts, !levels.isEmpty, !ModelCatalog.shared.isPlain(offer.id, of: id) else { return nil }
        // Longer thinking found no more mistakes in short texts, so the quickest level is the usual one.
        return chosenEfforts["\(id.rawValue) \(offer.id)"].flatMap(Effort.init).flatMap { levels.contains($0) ? $0 : nil } ?? levels.first
    }

    func choose(_ effort: Effort, for id: EngineID) {
        guard let model = cloudModel(of: id) else { return }
        chosenEfforts["\(id.rawValue) \(model.id)"] = effort.rawValue
    }

    func modelName(of id: EngineID, model: String?) -> String {
        guard let model else { return modelName(of: id) }
        if id == .local { return LocalModel.named(model).name }
        return ModelCatalog.shared.models(of: id).first { $0.id == model }?.name ?? model
    }

    struct Rival: Codable, Hashable {
        var engine: EngineID
        var model: String?
    }

    /// Models that can be put next to a result, the usual one of every other engine first.
    func rivals(for job: Assistant.Job) -> [Rival] {
        let ready = choices.filter { status(of: $0).isReady }
        let others = ready.filter { $0 != job.engine }.map { Rival(engine: $0) }
        let models = ready.flatMap { id -> [Rival] in
            let all = id == .local ? LocalModel.all.filter { $0.directory != nil }.map { ($0.id, $0.name) } : ModelCatalog.shared.models(of: id).map { ($0.id, $0.name) }
            return all.filter { id != job.engine || $0.1 != job.model }.map { Rival(engine: id, model: $0.0) }
        }
        return others + models
    }

    func modelName(of id: EngineID) -> String {
        switch id {
        case .local: LocalModel.named(localModel).name
        case .apple: id.shortTitle
        case .claude, .codex, .gemini, .grok, .server: cloudModel(of: id)?.name ?? id.shortTitle
        }
    }

    /// The language for a translation of this text.
    func translationTarget(for text: String) -> Language {
        let first = Language.named(translateInto) ?? Language.defaultPair(preferred: []).0
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let found = recognizer.dominantLanguage?.rawValue, Language.matching(system: found) == first else { return first }
        return Language.named(translateOtherwise) ?? first
    }

    func status(of id: EngineID) -> EngineStatus {
        switch id {
        case .local:
            LocalModel.named(localModel).directory == nil ? .needsSetup("Needs a one-time download") : .ready
        case .apple:
            AppleEngine.status
        case .claude, .codex, .gemini, .grok:
            id.tool.flatMap { CLITool.find($0.command) } == nil ? .unavailable("Needs \(id.tool?.name ?? id.title)") : .ready
        case .server(let url):
            LocalServers.shared.isGone(url) ? .needsSetup("Not running. Open it to use it.") : cloudModel(of: id) == nil ? .needsSetup("Open \(id.title) and add a model to it.") : .ready
        }
    }

    func destination(of id: EngineID) -> Destination {
        switch id {
        case .local, .apple: .thisMac
        case .claude, .codex, .gemini, .grok: .cloud
        case .server(let url): ServerEngine.isLocal(url) ? .localServer : .cloud
        }
    }
}

/// Where the text goes.
enum Destination {
    case thisMac, localServer, cloud

    var icon: String {
        switch self {
        case .thisMac: "lock.fill"
        case .localServer: "server.rack"
        case .cloud: "cloud.fill"
        }
    }

    var explanation: String {
        switch self {
        case .thisMac: "Your text stays on this Mac"
        case .localServer: "Your text goes to a server on this Mac. With a cloud model, that server sends it on."
        case .cloud: "Your text is sent to the cloud"
        }
    }
}
