import Foundation
import M8WriteCore

/// Any server with an address: a provider with a key, or an app that runs models on this Mac.
nonisolated struct ServerEngine: WritingEngine {
    var url: String
    var provider: Provider?
    var model: String
    var key: String?
    /// `nil` for a model that is known to reject the setting.
    var effort: Effort?

    init(url: String, model: String = "", key: String? = nil, effort: Effort? = .low) {
        self.url = url
        self.model = model
        self.key = key
        self.effort = effort
        provider = Provider.at(url)
    }

    /// Such a server can still forward the text: Ollama offers cloud models through its local address.
    static func isLocal(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
    }

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    try await run(request) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: friendly(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func models(timeout: TimeInterval = 30) async throws -> [CloudModel] {
        do { return offering(ModelList.server(try await get("models", timeout: timeout))) } catch { throw friendly(error) }
    }

    private func offering(_ models: [CloudModel]) -> [CloudModel] {
        models.map { model in
            var model = model
            model.efforts = provider?.efforts ?? []
            return model
        }
    }

    /// Fails when the key is not accepted, and answers with the models it opens.
    func connect() async throws -> [CloudModel] {
        do {
            if let check = provider?.keyCheck, check != "models" { _ = try await get(check, timeout: 30) }
            let (data, response) = try await Self.session.data(for: makeRequest("models", timeout: 30))
            // Some servers have no list.
            let hasNoList = [404, 405, 501].contains((response as? HTTPURLResponse)?.statusCode)
            if provider != nil || model.isEmpty || !hasNoList, let error = failure(response, body: data) { throw error }
            let models = offering(ModelList.server(data))
            // Others show it to everyone, so only a short request tells whether an unknown server accepts the key.
            if provider == nil, let model = model.isEmpty ? ModelList.recommended(for: .server(url), in: models)?.id : model, !model.isEmpty {
                var engine = self
                engine.model = model
                try await engine.run(EngineRequest(system: "Answer with one word.", user: "Say OK.")) { _ in }
            }
            return models
        } catch { throw friendly(error) }
    }

    /// The address without anything that could carry a secret, because addresses are saved in plain settings.
    static func check(_ url: String, key: String?) throws -> URL {
        guard let address = URLComponents(string: url), let host = address.host, !host.isEmpty, let result = address.url,
              address.scheme == "https" || address.scheme == "http"
        else { throw EngineError("Enter a full address, such as https://example.com/v1.") }
        guard address.user == nil, address.password == nil, address.query == nil, address.fragment == nil else {
            throw EngineError("Leave names, passwords and anything after “?” out of the address. The key has its own field.")
        }
        guard address.scheme == "https" || key?.isEmpty != false || isLocal(url) else {
            throw EngineError("Use an address that starts with https://, so nobody on the way can read your key.")
        }
        return result
    }

    /// A redirect would hand the text and the key to an address nobody has agreed to.
    private final class StaysPut: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest) async -> URLRequest? { nil }
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: StaysPut(), delegateQueue: nil)

    private func get(_ path: String, timeout: TimeInterval) async throws -> Data {
        var request = try makeRequest(path, timeout: timeout)
        if provider?.format == .anthropic { request.url?.append(queryItems: [URLQueryItem(name: "limit", value: "1000")]) }
        let (data, response) = try await Self.session.data(for: request)
        if let error = failure(response, body: data) { throw error }
        return data
    }

    private func run(_ request: EngineRequest, yield: (String) -> Void) async throws {
        guard !model.isEmpty else { throw EngineError("Choose a model in Settings → Engines.") }
        var (bytes, response) = try await send(request, effort: effort)
        // Some models have no setting for how long to think and reject a request that has one.
        if provider != nil, effort != nil, let code = (response as? HTTPURLResponse)?.statusCode, code == 400 || code == 422 {
            var body = Data()
            for try await byte in bytes.prefix(16_384) { body.append(byte) }
            if String(decoding: body, as: UTF8.self).localizedCaseInsensitiveContains("api key"), let error = failure(response, body: body) { throw error }
            (bytes, response) = try await send(request, effort: nil)
            if (response as? HTTPURLResponse)?.statusCode == 200 { await ModelCatalog.shared.notePlain(model, of: .server(url)) }
        }
        if (response as? HTTPURLResponse)?.statusCode != 200 {
            var body = Data()
            for try await byte in bytes.prefix(16_384) { body.append(byte) }
            throw failure(response, body: body) ?? EngineError(StreamMessage.interrupted)
        }
        let parse = provider?.format == .anthropic ? AnthropicStream.parse : ChatCompletionsStream.parse
        var collector = AnswerCollector()
        var lines = LineSplitter()
        func read(_ line: String) throws {
            for event in parse(line) {
                if let answer = collector.add(event) { yield(answer) }
            }
            if let failure = collector.failure { throw EngineError(failure) }
        }
        for try await byte in bytes {
            if let line = try lines.add(byte) { try read(line) }
        }
        if let line = try lines.finish() { try read(line) }
        guard collector.isDone else { throw EngineError(StreamMessage.interrupted) }
    }

    private func send(_ request: EngineRequest, effort: Effort?) async throws -> (URLSession.AsyncBytes, URLResponse) {
        var http = try makeRequest(provider?.format == .anthropic ? "messages" : "chat/completions", timeout: 120)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.httpBody = try JSONSerialization.data(withJSONObject: Provider.body(for: request, model: model, at: provider, effort: effort))
        return try await Self.session.bytes(for: http)
    }

    private func makeRequest(_ path: String, timeout: TimeInterval) throws -> URLRequest {
        var request = URLRequest(url: try Self.check(url, key: key).appending(path: path), timeoutInterval: timeout)
        if provider?.format == .anthropic { request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version") }
        if let key, !key.isEmpty {
            if provider?.format == .anthropic {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
            } else {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        }
        return request
    }

    private func failure(_ response: URLResponse, body: Data) -> EngineError? {
        guard let code = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) else { return nil }
        let name = provider?.name ?? "The server"
        let parsed = try? JSONSerialization.jsonObject(with: body)
        // Google wraps its errors in a list.
        let json = parsed as? [String: Any] ?? (parsed as? [[String: Any]])?.first
        let message = json.flatMap(ChatCompletionsStream.errorMessage)
        // xAI and Google answer a wrong key with 400.
        if code == 401 || code == 400 && message?.localizedCaseInsensitiveContains("api key") == true {
            return EngineError(key?.isEmpty == false ? "\(name) did not accept this key. Check that it is copied in full." : "\(name) needs a key.")
        }
        if (300..<400).contains(code) { return EngineError("\(name) wants to pass the request on to another address. Enter that address instead.") }
        if code == 402 { return EngineError("The \(name) account has no credit left.") }
        return EngineError(message ?? "\(name) answered with an error (\(code)).")
    }

    private func friendly(_ error: Error) -> Error {
        guard let failure = error as? URLError else { return error }
        switch failure.code {
        case .cancelled: return CancellationError()
        case .cannotConnectToHost where Self.isLocal(url): return EngineError("Nothing answers at \(url). Start the app that runs your models.")
        default: return EngineError(failure.localizedDescription)
        }
    }
}
