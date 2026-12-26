import Foundation
import M8WriteCore
import HuggingFace
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

nonisolated struct LocalModel: Identifiable, Hashable, Sendable {
    var id: String
    /// The exact upload that was tried, so that nobody can swap the files later.
    var revision: String
    var name: String
    /// What sets it apart from the others here. The measurements are in the README.
    var strength: String
    var gigabytes: Double
    var logo: Logo

    static let all = [
        LocalModel(id: "mlx-community/gemma-4-e4b-it-4bit", revision: "475b9088d29754a3379866cf5aeb6b41acd313c2", name: "Gemma 4 E4B", strength: "Most accurate", gigabytes: 5.2, logo: .gemma),
        LocalModel(id: "mlx-community/gemma-4-e2b-it-4bit", revision: "238767527555cb75a05732a84dff5d6ba0dd6809", name: "Gemma 4 E2B", strength: "Fastest", gigabytes: 3.6, logo: .gemma),
        LocalModel(id: "mlx-community/Qwen3.5-4B-4bit", revision: "0e7ffd5c629ef7719d4cbc04069232580bfa9d9c", name: "Qwen 3.5 4B", strength: "Smallest download", gigabytes: 3.1, logo: .qwen),
    ]

    /// The larger model takes about 6 GB of memory while it works, too much for a Mac with 8 GB.
    static let recommended = all[ProcessInfo.processInfo.physicalMemory > 12_000_000_000 ? 0 : 1]

    static func named(_ id: String) -> LocalModel { all.first { $0.id == id } ?? recommended }

    private static let root = Storage.folder.appending(path: "Models", directoryHint: .isDirectory)
    static let cache = HubCache(cacheDirectory: root)

    /// Written only after every file has arrived, so a half-finished download never looks ready.
    private var marker: URL { Self.root.appending(path: id.replacing("/", with: "--") + ".ready") }

    var directory: URL? {
        guard let path = try? String(contentsOf: marker, encoding: .utf8) else { return nil }
        let url = Self.root.appending(path: path, directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: url.appending(path: "config.json").path) ? url : nil
    }

    func markReady(at directory: URL) throws {
        let base = Self.root.standardizedFileURL.path + "/"
        try directory.standardizedFileURL.path.replacing(base, with: "").write(to: marker, atomically: true, encoding: .utf8)
    }

    func delete() throws {
        try? FileManager.default.removeItem(at: marker)
        guard let repo = Repo.ID(rawValue: id) else { return }
        let folder = Self.cache.repoDirectory(repo: repo, kind: .model)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func download(progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        guard let repo = Repo.ID(rawValue: id) else { throw EngineError("Unknown model.") }
        let client = HubClient(host: HubClient.defaultHost, cache: Self.cache)
        let directory = try await client.downloadSnapshot(
            of: repo, revision: revision, matching: ["*.safetensors", "*.json", "*.jinja"],
            progressHandler: { progress($0.fractionCompleted) })
        try Task.checkCancellation()
        // Without a network, the library hands over whatever an earlier attempt has left.
        guard Self.isComplete(directory) else { throw EngineError("The download of \(name) did not finish. Try again.") }
        try markReady(at: directory)
    }

    private static func isComplete(_ directory: URL) -> Bool {
        struct Index: Decodable { var weight_map: [String: String] }
        func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: directory.appending(path: file).path) }
        guard has("config.json"), has("tokenizer.json"), has("tokenizer_config.json") else { return false }
        guard let data = try? Data(contentsOf: directory.appending(path: "model.safetensors.index.json")) else { return has("model.safetensors") }
        guard let index = try? JSONDecoder().decode(Index.self, from: data), !index.weight_map.isEmpty else { return false }
        return Set(index.weight_map.values).allSatisfy { has($0) }
    }
}

/// Keeps one model in memory and drops it after a few idle minutes.
actor LocalModelRuntime {
    static let shared = LocalModelRuntime()

    private var loaded: (id: String, container: ModelContainer)?
    private var loading: (id: String, task: Task<ModelContainer, Error>)?
    private var idleTimer: Task<Void, Never>?

    func container(for model: LocalModel) async throws -> ModelContainer {
        scheduleUnload()
        if let loaded, loaded.id == model.id { return loaded.container }
        if let loading, loading.id == model.id { return try await loading.task.value }
        guard let directory = model.directory else {
            throw EngineError("Download \(model.name) in Settings → Engines first.")
        }
        loaded = nil
        let task = Task {
            Memory.cacheLimit = 128 * 1024 * 1024
            return try await loadModelContainer(from: directory, using: #huggingFaceTokenizerLoader())
        }
        loading = (model.id, task)
        defer { if loading?.id == model.id { loading = nil } }
        let container = try await task.value
        loaded = (model.id, container)
        return container
    }

    func unload() {
        idleTimer?.cancel()
        loaded = nil
        Memory.clearCache()
    }

    private func scheduleUnload() {
        idleTimer?.cancel()
        idleTimer = Task {
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { unload() }
        }
    }
}

nonisolated struct LocalEngine: WritingEngine {
    var model: LocalModel

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    let container = try await LocalModelRuntime.shared.container(for: model)
                    // Only stops a runaway answer. A token is at least one byte, so a full rewrite always fits.
                    let limit = request.user.utf8.count + 2048
                    let session = ChatSession(
                        container, instructions: request.system,
                        generateParameters: GenerateParameters(maxTokens: limit, temperature: 0),
                        additionalContext: ["enable_thinking": false])
                    var answer = ""
                    for try await event in session.streamDetails(to: request.user) {
                        try Task.checkCancellation()
                        switch event {
                        case .chunk(let part):
                            answer += part
                            continuation.yield(answer)
                        case .info(let info):
                            if case .length = info.stopReason { throw EngineError(StreamMessage.cutShort) }
                        default: break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
