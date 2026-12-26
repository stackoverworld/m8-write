import Foundation

/// How long a model thinks before it answers. Higher levels exist, but they only make a few sentences slower.
public enum Effort: String, Codable, CaseIterable, Sendable {
    case low, medium, high
    public var title: String { rawValue.capitalized }
}

/// A cloud model as its own command-line tool describes it.
public struct CloudModel: Codable, Hashable, Identifiable, Sendable {
    /// What the tool accepts as a model name. For Claude this can be an alias such as `sonnet`, which always means the newest one.
    public var id: String
    public var name: String
    public var detail: String
    /// Empty when the model has no such setting. `nil` in lists saved by M8 Write 1.0.
    public var efforts: [Effort]?
    /// Answers sooner for more of the plan's allowance.
    public var hasFastMode: Bool?

    public init(id: String, name: String, detail: String, efforts: [Effort] = [], hasFastMode: Bool = false) {
        self.id = id
        self.name = name
        self.detail = detail
        self.efforts = efforts
        self.hasFastMode = hasFastMode
    }
}

public enum ModelList {
    /// Starts a session without sending a message, so asking costs nothing.
    public static let claudeQuestion = #"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n"

    public static func claude(_ output: Data) -> [CloudModel] {
        for line in output.split(separator: 0x0A) {
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any], json["type"] as? String == "control_response",
                  let models = ((json["response"] as? [String: Any])?["response"] as? [String: Any])?["models"] as? [[String: Any]]
            else { continue }
            return models.compactMap { model in
                // "overflow" marks older versions, and "default" repeats another entry.
                guard let id = model["value"] as? String, id != "default", model["overflow"] as? Bool != true,
                      let name = model["displayName"] as? String
                else { return nil }
                let levels = model["supportedEffortLevels"] as? [String] ?? []
                return CloudModel(id: id, name: name, detail: model["description"] as? String ?? "", efforts: levels.compactMap(Effort.init))
            }
        }
        return []
    }

    public static func codex(_ output: Data) -> [CloudModel] {
        let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any]
        return (json?["models"] as? [[String: Any]] ?? [])
            .filter { $0["visibility"] as? String == "list" }
            .sorted { ($0["priority"] as? Int ?? .max) < ($1["priority"] as? Int ?? .max) }
            .compactMap { model in
                guard let id = model["slug"] as? String else { return nil }
                let levels = model["supported_reasoning_levels"] as? [[String: Any]] ?? []
                return CloudModel(
                    id: id, name: model["display_name"] as? String ?? id, detail: model["description"] as? String ?? "",
                    efforts: levels.compactMap { ($0["effort"] as? String).flatMap(Effort.init) },
                    hasFastMode: (model["additional_speed_tiers"] as? [String])?.contains("fast") == true)
            }
    }

    /// `agy models` prints one line per model and thinking level: `gemini-helium-low<TAB>Gemini Helium (Low)`. They become one model, named by its lowest level.
    /// The list depends on the account, and a paid one also gets models that come without levels.
    public static func gemini(_ output: Data) -> [CloudModel] {
        let levels = ["minimal", "low", "medium", "high", "xhigh", "max"]
        var found: [(name: String, id: String, level: Int, efforts: [Effort])] = []
        for line in String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t").map(String.init)
            // The orchestrator runs several models on one task, which is far too slow for a sentence.
            guard parts.count == 2, !parts[0].contains("orchestrator") else { continue }
            let level = levels.firstIndex { parts[0].hasSuffix("-" + $0) }
            var name = parts[1]
            if level != nil, let bracket = name.range(of: " (", options: .backwards) { name = String(name[..<bracket.lowerBound]) }
            let effort = level.flatMap { Effort(rawValue: levels[$0]) }.map { [$0] } ?? []
            if let index = found.firstIndex(where: { $0.name == name }) {
                if level ?? -1 < found[index].level { (found[index].id, found[index].level) = (parts[0], level ?? -1) }
                found[index].efforts += effort
            } else {
                found.append((name, parts[0], level ?? -1, effort))
            }
        }
        return found.map { model in
            CloudModel(id: model.id, name: model.name, detail: "", efforts: Effort.allCases.filter(model.efforts.contains))
        }
    }

    /// The name `agy` has for this model at another level.
    public static func gemini(_ id: String, at effort: Effort) -> String {
        guard let level = ["minimal", "low", "medium", "high", "xhigh", "max"].first(where: { id.hasSuffix("-" + $0) }) else { return id }
        return id.dropLast(level.count) + effort.rawValue
    }

    /// `grok models` prints a list such as `  * grok-4.6 (default)`, with the default first. Some plans add models of other companies.
    public static func grok(_ output: Data) -> [CloudModel] {
        String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(separator: " ")
            guard words.count >= 2, words[0] == "*" || words[0] == "-" else { return nil }
            let id = String(words[1])
            return CloudModel(id: id, name: id.split(separator: "-").map(\.capitalized).joined(separator: " "), detail: "")
        }
    }

    /// `GET /models` of a server, newest first where the server says how old its models are.
    public static func server(_ output: Data) -> [CloudModel] {
        let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any]
        let entries = (json?["data"] as? [[String: Any]] ?? []).enumerated().map { index, entry in
            (entry: entry, index: index, age: entry["created"] as? Double ?? 0, date: entry["created_at"] as? String ?? "")
        }
        .sorted { ($1.age, $1.date, $0.index) < ($0.age, $0.date, $1.index) }
        .map(\.entry)

        var seen = Set<String>()
        let models = entries.compactMap { entry -> CloudModel? in
            // OpenRouter adds aliases that start with "~" and slow batch copies.
            guard let raw = entry["id"] as? String, !raw.hasPrefix("~"), !raw.hasSuffix(":batch"), writes(entry, id: raw) else { return nil }
            // Google's list says "models/gemini-helium" for what a request calls "gemini-helium".
            let id = raw.hasPrefix("models/") ? String(raw.dropFirst(7)) : raw
            guard seen.insert(id).inserted else { return nil }
            return CloudModel(id: id, name: entry["display_name"] as? String ?? entry["name"] as? String ?? id, detail: "")
        }
        // A dated copy of a model that is also listed without the date only makes the menu longer.
        return models.filter { model in
            guard let date = model.id.range(of: #"-(\d{4}-\d{2}-\d{2}|\d{8}|\d{4})$"#, options: .regularExpression) else { return true }
            let base = model.id[..<date.lowerBound]
            return !seen.contains(String(base)) && !seen.contains(base + "-latest")
        }
    }

    private static let otherKinds = [
        "embed", "tts", "whisper", "transcri", "audio", "realtime", "image", "imagine", "imagen", "video", "veo", "sora", "dall-e",
        "moderation", "guard", "ocr", "babbage", "davinci", "gpt-3.5-turbo-instruct", "computer-use", "multi-agent", "orpheus", "lyria", "robotics", "aqa",
    ]

    /// Lists mix in models that draw, listen or search.
    private static func writes(_ entry: [String: Any], id: String) -> Bool {
        if let capabilities = entry["capabilities"] as? [String: Any], let chat = capabilities["completion_chat"] as? Bool { return chat }
        if let output = (entry["architecture"] as? [String: Any])?["output_modalities"] as? [String] { return output == ["text"] }
        let id = id.lowercased()
        return !otherKinds.contains { id.contains($0) }
    }

    /// Editing a few sentences needs a quick family, not the flagship a tool would start with.
    public static func recommended(for engine: EngineID, in models: [CloudModel]) -> CloudModel? {
        let families: [String] = switch engine {
        // Through the plan, Haiku is slower than Sonnet, leaves mistakes in and rewrites casual language.
        case .claude: ["sonnet"]
        case .codex: ["luna"]
        case .gemini: ["helium"]
        // Models of other companies cost extra there.
        case .grok: ["grok"]
        case .server(let url): Provider.at(url)?.quickModels ?? []
        case .local, .apple: []
        }
        for family in families {
            let matches = models.filter { $0.id.contains(family) && !$0.id.contains("preview") }
            // "gpt-6-luna-pro" is a slower sibling of "gpt-6-luna".
            if let model = matches.first(where: { $0.id.hasSuffix(family) }) ?? matches.first { return model }
        }
        return models.first { !$0.id.contains("preview") } ?? models.first
    }
}
