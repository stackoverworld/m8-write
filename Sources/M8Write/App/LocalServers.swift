import Foundation
import M8WriteCore
import Observation

/// Finds apps that run models on this Mac. Each listens on its own well-known port and needs no key.
@Observable
final class LocalServers {
    static let shared = LocalServers()

    struct App: Hashable, Identifiable {
        var name: String
        var port: Int
        var logo: Logo?
        var id: Int { port }
        var url: String { "http://localhost:\(port)/v1" }
    }

    static let apps = [
        App(name: "Ollama", port: 11434, logo: .ollama),
        App(name: "LM Studio", port: 1234, logo: .lmstudio),
        App(name: "Jan", port: 1337),
        App(name: "Llama", port: 9931),
        App(name: "Msty", port: 11964),
        App(name: "Local server", port: 8080),
    ]

    static func app(at url: String) -> App? {
        apps.first { $0.url == url }
    }

    /// Running apps that have at least one model for writing.
    private(set) var found: [App] = []
    private(set) var hasLooked = false

    /// Whether a server that was found here, and not connected by hand, is running. Unknown until the first look.
    func isGone(_ url: String) -> Bool {
        hasLooked && Self.app(at: url) != nil && !Settings.shared.servers.contains(url) && !found.contains { $0.url == url }
    }

    /// Looks again if the person uses such a server or had one running, so that menus do not offer one that has stopped.
    func lookIfUsed() {
        let used = [Settings.shared.engine] + CommandStore.shared.commands.compactMap(\.engine)
        guard !found.isEmpty || used.contains(where: { Self.app(at: $0.rawValue) != nil }) else { return }
        Task { await look() }
    }

    func look() async {
        // One that was connected by hand can need its key to answer in full.
        let apps = Self.apps.filter { !Settings.shared.servers.contains($0.url) }
        let answers = await withTaskGroup(of: (App, [CloudModel]).self) { group in
            for app in apps {
                group.addTask { (app, (try? await ServerEngine(url: app.url).models(timeout: 2)) ?? []) }
            }
            var answers: [App: [CloudModel]] = [:]
            for await (app, models) in group { answers[app] = models }
            return answers
        }
        guard !Task.isCancelled else { return }
        let next = apps.filter { answers[$0]?.isEmpty == false && !Settings.shared.servers.contains($0.url) }
        for app in next { ModelCatalog.shared.set(answers[app] ?? [], for: .server(app.url)) }
        if next != found { found = next }
        hasLooked = true
    }
}
