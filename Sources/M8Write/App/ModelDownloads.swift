import Foundation
import Observation

@Observable
final class ModelDownloads {
    static let shared = ModelDownloads()

    private(set) var progress: [String: Double] = [:]
    private(set) var errors: [String: String] = [:]
    /// Bumped when files on disk change, because views cannot observe the file system.
    private(set) var revision = 0
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    func isReady(_ model: LocalModel) -> Bool {
        _ = revision
        return model.directory != nil
    }

    func start(_ model: LocalModel) {
        guard tasks[model.id] == nil else { return }
        errors[model.id] = nil
        progress[model.id] = 0
        tasks[model.id] = Task {
            do {
                try await model.download { [self] in
                    guard tasks[model.id] != nil else { return }
                    progress[model.id] = $0
                }
                // The first model on this Mac is the one to use.
                if LocalModel.named(Settings.shared.localModel).directory == nil { Settings.shared.localModel = model.id }
            } catch {
                if !Task.isCancelled { errors[model.id] = error.localizedDescription }
            }
            progress[model.id] = nil
            tasks[model.id] = nil
            revision += 1
        }
    }

    func cancel(_ model: LocalModel) { tasks[model.id]?.cancel() }

    func delete(_ model: LocalModel) {
        Task {
            await LocalModelRuntime.shared.unload()
            do { try model.delete() } catch { errors[model.id] = error.localizedDescription }
            revision += 1
        }
    }
}
