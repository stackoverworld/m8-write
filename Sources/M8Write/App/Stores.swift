import Foundation
import M8WriteCore
import Observation

nonisolated enum Storage {
    #if DEBUG
    private static let folderName = "M8 Write Debug"
    #else
    private static let folderName = "M8 Write"
    #endif

    static let folder: URL = {
        let url = URL.applicationSupportDirectory.appending(path: folderName, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = folder.appending(path: name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(type, from: data)
        } catch {
            // The next save would overwrite a file that a person may want to repair by hand.
            let backup = folder.appending(path: name + ".broken")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: url, to: backup)
            return nil
        }
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let url = folder.appending(path: name)
        guard let data = try? encoder.encode(value) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

@Observable
final class CommandStore {
    static let shared = CommandStore()

    var commands: [Command] {
        didSet {
            guard commands != oldValue else { return }
            Storage.save(commands, to: "commands.json")
            onChange?()
        }
    }

    @ObservationIgnored var onChange: (() -> Void)?

    var enabled: [Command] { commands.filter(\.isEnabled) }

    private init() {
        let saved = Storage.load([Command].self, from: "commands.json")
        guard let saved, UserDefaults.standard.integer(forKey: "commandsVersion") < Command.currentVersion else {
            commands = saved ?? Command.builtIns
            UserDefaults.standard.set(Command.currentVersion, forKey: "commandsVersion")
            return
        }
        commands = Command.updated(saved)
        Storage.save(commands, to: "commands.json")
        UserDefaults.standard.set(Command.currentVersion, forKey: "commandsVersion")
    }

    func restoreMissingBuiltIns() {
        let names = Set(commands.map(\.name)), ids = Set(commands.map(\.id))
        commands += Command.builtIns.filter { !names.contains($0.name) && !ids.contains($0.id) }
    }
}

struct HistoryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date.now
    var command: String
    var icon: String
    var original: String
    var result: String
    /// Missing in entries saved by the first version.
    var model: String?
}

@Observable
final class HistoryStore {
    static let shared = HistoryStore()
    private static let limit = 100

    private(set) var entries: [HistoryEntry]

    private init() { entries = Storage.load([HistoryEntry].self, from: "history.json") ?? [] }

    func add(_ entry: HistoryEntry) {
        guard Settings.shared.keepsHistory else { return }
        entries = Array(([entry] + entries).prefix(Self.limit))
        Storage.save(entries, to: "history.json")
    }

    func remove(_ ids: Set<UUID>) {
        entries.removeAll { ids.contains($0.id) }
        Storage.save(entries, to: "history.json")
    }

    func clear() {
        entries = []
        Storage.save(entries, to: "history.json")
    }
}
