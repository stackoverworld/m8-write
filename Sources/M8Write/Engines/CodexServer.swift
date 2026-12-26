import Foundation
import M8WriteCore

/// One `codex app-server`, kept open while M8 Write is in use, because every new process spends over a second on connecting.
/// `codex exec` is no way around it: it shows nothing until the answer is complete, adds the person's AGENTS.md and follows the system's settings, which can send the text elsewhere.
actor CodexServer {
    static let shared = CodexServer()

    /// Called when the panel opens, so that the connection is ready by the time a command is chosen.
    nonisolated static func warmUp() { Task { try? await shared.connect() } }

    private static let passesOn = "Codex is set up to pass texts on to another address, program or log, so M8 Write does not use it. Choose another engine."
    private static let notStarted = "Codex did not start. Run “codex” in Terminal to see why, or choose another engine."
    private static let tooOld = "This version of Codex cannot keep its tools and your own instructions out of the text. Update Codex, then try again."

    /// The server understood the call and said no.
    private struct Refusal: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    private final class Connection {
        let process: Process
        let input: FileHandle
        /// A server that has stopped reading blocks whoever writes, and that must not be the actor.
        let writer = DispatchQueue(label: "codex-server-input")
        var lastID = 0
        var replies: [Int: CheckedContinuation<Data, Error>] = [:]
        var threads: [String: AsyncStream<String>.Continuation] = [:]
        /// Requests that have no thread yet.
        var starting = 0
        var isIdle: Bool { threads.isEmpty && starting == 0 }

        init(process: Process, input: FileHandle) {
            self.process = process
            self.input = input
        }
    }

    private var connection: Connection?
    private var opening: Task<Void, Error>?
    private var idle: Task<Void, Never>?

    func answer(_ request: EngineRequest, model: String?, effort: Effort, isFast: Bool, yield: @Sendable (String) -> Void) async throws {
        let (connection, thread, lines) = try await startThread(system: request.system, model: model, isFast: isFast)
        var turn: String?
        var collector = AnswerCollector()
        do {
            try Task.checkCancellation()
            let input: [String: Any] = ["threadId": thread, "effort": effort.rawValue, "input": [["type": "text", "text": request.user]]]
            turn = (try await call("turn/start", input, on: connection)["turn"] as? [String: Any])?["id"] as? String
            reading: for await line in lines {
                for event in CodexServerStream.parse(line: line) {
                    if let answer = collector.add(event), !answer.isEmpty { yield(answer) }
                }
                if let failure = collector.failure { throw EngineError(failure) }
                if collector.isDone { break reading }
            }
            try Task.checkCancellation()
            guard collector.isDone, !collector.answer.isEmpty else { throw EngineError(StreamMessage.interrupted) }
            leave(thread, turn: nil, on: connection)
        } catch {
            leave(thread, turn: collector.isDone ? nil : turn, on: connection)
            // The next request starts afresh, in case the sign-in or the tool itself has changed.
            if !Task.isCancelled, connection.isIdle { close(connection) }
            if error is EngineError || error is Refusal { throw EngineError(CLITool.friendly(error.localizedDescription, tool: "codex")) }
            throw error
        }
    }

    private func startThread(system: String, model: String?, isFast: Bool) async throws -> (Connection, String, AsyncStream<String>) {
        try await connect()
        guard let connection else { throw EngineError(StreamMessage.interrupted) }
        connection.starting += 1
        defer { connection.starting -= 1 }
        // Codex may connect to its provider while a thread starts and pass the instructions along, so an empty one shows first where they would go.
        let probe = try await isolatedThread(system: "Answer briefly.", model: model, isFast: isFast, on: connection)
        send("thread/unsubscribe", ["threadId": probe], on: connection)
        let thread = try await isolatedThread(system: system, model: model, isFast: isFast, on: connection)
        let (lines, continuation) = AsyncStream<String>.makeStream()
        connection.threads[thread] = continuation
        return (connection, thread, lines)
    }

    /// Fails unless the answer alone comes back from OpenAI and nobody else gets to see the text.
    private func isolatedThread(system: String, model: String?, isFast: Bool, on connection: Connection) async throws -> String {
        // Asked every time, because the person can change them while the server runs.
        let rules = try await call("configRequirements/read", [:], on: connection)["requirements"] as? [String: Any]
        guard let settings = try await call("config/read", [:], on: connection)["config"] as? [String: Any],
              CodexSettings.keepTextPrivate(settings), CodexSettings.rulesKeepTextPrivate(rules)
        else { throw EngineError(Self.passesOn) }
        var parameters: [String: Any] = [
            "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never", "modelProvider": "openai", "cwd": try CLITool.workingDirectory().path,
            // Leaves out AGENTS.md, every tool, and the program that `notify` would hand the text to.
            "isolatedDynamicTools": true, "dynamicTools": [String](), "environments": [String](), "config": ["web_search": "disabled"],
            "baseInstructions": system, "developerInstructions": "Follow the system instructions.",
            // Without a value, the person's own setting for Codex would count.
            "serviceTier": isFast ? "fast" : NSNull(),
        ]
        parameters["model"] = model
        // Asking for the settings takes a moment, too, and Codex may pass the instructions along at once.
        try Task.checkCancellation()
        let answer: [String: Any]
        do { answer = try await call("thread/start", parameters, on: connection) } catch let refusal as Refusal {
            throw EngineError(CLITool.friendly(refusal.message, tool: "codex"))
        }
        guard let thread = (answer["thread"] as? [String: Any])?["id"] as? String else { throw EngineError(StreamMessage.interrupted) }
        do {
            // Older versions ignore what they do not know.
            guard answer["isolatedDynamicTools"] as? Bool == true else { throw EngineError(Self.tooOld) }
            // A company can fix another provider, and that wins over the one asked for.
            guard answer["modelProvider"] as? String == "openai" else { throw EngineError(Self.passesOn) }
            // Programs that a company starts with every prompt stay on even in the isolated mode, and only the thread itself lists them all.
            let lists: [[String: Any]]?
            do { lists = try await call("hooks/list", ["threadId": thread], on: connection)["data"] as? [[String: Any]] } catch is Refusal { throw EngineError(Self.tooOld) }
            guard CodexSettings.hooksKeepTextPrivate(lists) else { throw EngineError(Self.passesOn) }
        } catch {
            send("thread/unsubscribe", ["threadId": thread], on: connection)
            throw error
        }
        return thread
    }

    /// Threads live only in the server's memory, and this frees them.
    private func leave(_ thread: String, turn: String?, on connection: Connection) {
        connection.threads.removeValue(forKey: thread)?.finish()
        if let turn { send("turn/interrupt", ["threadId": thread, "turnId": turn], on: connection) }
        send("thread/unsubscribe", ["threadId": thread], on: connection)
        closeWhenIdle()
    }

    // MARK: Connection

    private func connect() async throws {
        closeWhenIdle()
        if let opening { return try await opening.value }
        if connection != nil { return }
        let task = Task { try await start() }
        opening = task
        defer { opening = nil }
        try await task.value
    }

    private func start() async throws {
        guard let binary = CLITool.find("codex") else { throw EngineError("Codex is not installed.") }
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = binary
        process.arguments = ["app-server"]
        process.environment = CLITool.environment(for: binary)
        process.currentDirectoryURL = try CLITool.workingDirectory()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let connection = Connection(process: process, input: stdin.fileHandleForWriting)
        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return continuation.finish()
            }
            continuation.yield(data)
        }
        process.terminationHandler = { process in
            continuation.finish()
            CLITool.finished(process.processIdentifier)
        }
        do { try CLITool.start(process) } catch { throw error is CancellationError ? error : EngineError(Self.notStarted) }
        self.connection = connection
        let group = process.processIdentifier
        Task {
            var lines = LineSplitter()
            do {
                for await chunk in chunks {
                    for byte in chunk { if let line = try lines.add(byte) { receive(line, group: group) } }
                }
            } catch {}
            lost(group)
        }
        do {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
            _ = try await call("initialize", ["clientInfo": ["name": "m8_write", "title": "M8 Write", "version": version], "capabilities": ["experimentalApi": true]], on: connection)
            write(["method": "initialized"], to: connection)
        } catch {
            close(connection)
            throw EngineError(Self.notStarted)
        }
    }

    private func receive(_ line: String, group: pid_t) {
        guard let connection, connection.process.processIdentifier == group,
              let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        else { return }
        guard json["method"] != nil else {
            guard let id = json["id"] as? Int, let reply = connection.replies.removeValue(forKey: id) else { return }
            if let error = json["error"] as? [String: Any] { return reply.resume(throwing: Refusal(message: error["message"] as? String ?? StreamMessage.interrupted)) }
            return reply.resume(returning: Data(line.utf8))
        }
        if let id = json["id"] { write(["id": id, "error": ["code": -32601, "message": "M8 Write does not do this."]], to: connection) }
        if let thread = (json["params"] as? [String: Any])?["threadId"] as? String { connection.threads[thread]?.yield(line) }
    }

    /// These calls only prepare things and are answered at once. A server that stays silent is stuck, and closing it ends every wait.
    private func call(_ method: String, _ parameters: [String: Any], on connection: Connection) async throws -> [String: Any] {
        let group = connection.process.processIdentifier
        let deadline = Task {
            try await Task.sleep(for: .seconds(15))
            lost(group)
        }
        defer { deadline.cancel() }
        let data = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Data, Error>) in
            // Nobody would answer on a connection that has just been closed.
            guard connection === self.connection else { return reply.resume(throwing: EngineError(StreamMessage.interrupted)) }
            let id = send(method, parameters, on: connection)
            connection.replies[id] = reply
        }
        return ((try JSONSerialization.jsonObject(with: data)) as? [String: Any])?["result"] as? [String: Any] ?? [:]
    }

    @discardableResult private func send(_ method: String, _ parameters: [String: Any], on connection: Connection) -> Int {
        connection.lastID += 1
        write(["id": connection.lastID, "method": method, "params": parameters], to: connection)
        return connection.lastID
    }

    private func write(_ message: [String: Any], to connection: Connection) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        connection.writer.async { [input = connection.input] in try? input.write(contentsOf: data + Data("\n".utf8)) }
    }

    private func closeWhenIdle() {
        idle?.cancel()
        idle = Task {
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled, let connection else { return }
            if connection.isIdle { close(connection) } else { closeWhenIdle() }
        }
    }

    private func lost(_ group: pid_t) {
        guard let connection, connection.process.processIdentifier == group else { return }
        close(connection)
    }

    private func close(_ connection: Connection) {
        if self.connection === connection { self.connection = nil }
        for reply in connection.replies.values { reply.resume(throwing: EngineError(StreamMessage.interrupted)) }
        for thread in connection.threads.values { thread.finish() }
        connection.replies = [:]
        connection.threads = [:]
        // Without input the server leaves by itself.
        connection.writer.async { [input = connection.input] in try? input.close() }
        let process = connection.process
        Task {
            try? await Task.sleep(for: .seconds(3))
            if process.isRunning { CLITool.stop(process.processIdentifier) }
        }
    }
}
