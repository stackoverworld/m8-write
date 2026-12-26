import Foundation
import M8WriteCore
import Synchronization

nonisolated enum CLITool {
    /// Requests whose tool still runs or whose traces are not removed yet. M8 Write waits for them before it quits.
    private static let running = Mutex((stops: [pid_t: @Sendable () -> Void](), isClosed: false))
    static var isIdle: Bool { running.withLock { $0.stops.isEmpty } }

    /// Starts the process unless M8 Write is quitting. `finished` must follow once nothing is left to clean up.
    static func start(_ process: Process, stop: (@Sendable () -> Void)? = nil) throws {
        try running.withLock {
            guard !$0.isClosed else { throw CancellationError() }
            try process.run()
            let group = process.processIdentifier
            $0.stops[group] = stop ?? { Self.stop(group) }
        }
    }

    static func finished(_ group: pid_t) { _ = running.withLock { $0.stops.removeValue(forKey: group) } }

    static func stopAll() {
        let stops = running.withLock {
            $0.isClosed = true
            return $0.stops.values.map { $0 }
        }
        for stop in stops { stop() }
        removeTexts()
    }

    /// Also runs at launch, for texts that a crash left behind.
    static func removeTexts() {
        guard let folder = try? workingDirectory() else { return }
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "txt" {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Foundation starts each tool as the leader of its own process group, so a negative number reaches its children too.
    static func stop(_ group: pid_t) {
        guard group > 1 else { return }
        kill(-group, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { kill(-group, SIGKILL) }
    }

    /// Apps opened from Finder do not get the shell's PATH.
    private static let searchPaths: [String] = {
        let home = NSHomeDirectory()
        let fixed = [
            "\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
            "\(home)/.grok/bin", "\(home)/.bun/bin", "\(home)/.volta/bin", "\(home)/.npm-global/bin", "\(home)/Library/pnpm",
        ]
        let nvm = "\(home)/.nvm/versions/node"
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []
        return fixed + versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
    }()

    static func find(_ name: String) -> URL? {
        searchPaths.lazy.map { URL(filePath: $0).appending(path: name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// A fixed list, because an inherited ANTHROPIC_API_KEY or ANTHROPIC_BASE_URL would silently change who is billed or who gets the text.
    private static let allowedVariables: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "__CF_USER_TEXT_ENCODING",
        "CLAUDE_CONFIG_DIR", "CODEX_HOME", "GROK_HOME", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE",
        "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
    ]

    static func environment(for binary: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { allowedVariables.contains($0.key) }
        let dirs = [binary.deletingLastPathComponent().path] + searchPaths + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = dirs.joined(separator: ":")
        return env
    }

    /// What a tool prints for a short question about itself. Empty when it is missing, fails or takes too long.
    /// A clean-up belongs to a request that M8 Write already waits for, so it may still start while M8 Write quits.
    static func output(of tool: String, input: String, arguments: [String]) async -> Data {
        await ask(tool, input: input, arguments: arguments, isCleanup: false).answer
    }

    static func ask(_ tool: String, input: String, arguments: [String], isCleanup: Bool) async -> (answer: Data, succeeded: Bool) {
        guard let binary = find(tool), let folder = try? workingDirectory() else { return (Data(), false) }
        return await Task.detached {
            let process = Process()
            let stdin = Pipe(), stdout = Pipe()
            process.executableURL = binary
            process.arguments = arguments
            process.environment = environment(for: binary)
            process.currentDirectoryURL = folder
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = isCleanup ? stdout : FileHandle.nullDevice
            guard (try? isCleanup ? process.run() : start(process)) != nil else { return (Data(), false) }
            let group = process.processIdentifier
            defer { if !isCleanup { finished(group) } }
            let timeout = Task {
                try await Task.sleep(for: .seconds(20))
                kill(-group, SIGKILL)
            }
            defer { timeout.cancel() }
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
            let answer = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()
            return (answer, process.terminationStatus == 0)
        }.value
    }

    static func friendly(_ message: String, tool: String) -> String {
        let lower = message.lowercased()
        if ["/login", "not logged in", "not signed in", "authentication required", "401"].contains(where: lower.contains) {
            return "You are signed out. Run “\(tool)” in Terminal, sign in, then try again."
        }
        return String(message.suffix(300))
    }

    /// An empty folder, so the tools find no project files or instructions to load.
    static func workingDirectory() throws -> URL {
        let url = URL.cachesDirectory.appending(path: "\(Bundle.main.bundleIdentifier ?? "dev.m8write.app")/cli", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

nonisolated struct ClaudeEngine: WritingEngine, Equatable {
    var model: String
    /// `nil` for a model without this setting.
    var effort: Effort?

    var arguments: [String] {
        [
            "-p", "--model", model, "--tools", "",
            "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
            "--no-session-persistence", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
        ] + (effort.map { ["--effort", $0.rawValue] } ?? [])
    }

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    if let spare = await ClaudeSpare.shared.take(for: self, system: request.system) {
                        let hasBegun = Mutex(false)
                        do {
                            try await spare.answer(request.user) { text in
                                hasBegun.withLock { $0 = true }
                                continuation.yield(text)
                            }
                            return continuation.finish()
                        } catch {
                            // It may have died or lost its sign-in while it waited, which a new one would not have.
                            let isFinal = [StreamMessage.cutShort, StreamMessage.filtered].contains(error.localizedDescription)
                            if Task.isCancelled || isFinal || hasBegun.withLock({ $0 }) { throw error }
                        }
                    }
                    for try await text in fromTheStart(request) { continuation.yield(text) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func fromTheStart(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        CLIRunner.stream(tool: "claude", missing: "Claude Code is not installed.", parse: ClaudeStream.parse) {
            CLICall(input: request.user, arguments: arguments, files: ["--system-prompt-file": request.system])
        }
    }
}

nonisolated struct CodexEngine: WritingEngine {
    /// `nil` leaves the choice to the tool, here and below.
    var model: String?
    var effort: Effort
    var isFast: Bool

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    try await CodexServer.shared.answer(request, model: model, effort: effort, isFast: isFast) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Google's Antigravity CLI, which replaced Gemini CLI for personal accounts.
nonisolated struct GeminiEngine: WritingEngine {
    var model: String?

    /// It has no switch that removes the tools, so every kind of access is denied. Paid credits stay untouched after the plan's limit.
    private static let settings = """
        {"useG1Credits":false,"permissions":{"deny":["command(*)","read_file(*)","write_file(*)","read_url(*)","execute_url(*)","mcp(*)"]}}
        """

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        CLIRunner.stream(tool: "agy", missing: "Antigravity CLI is not installed.", parse: GeminiStream.parse) {
            CLICall(input: GeminiStream.message(request.combined), arguments: [
                "--input-format", "stream-json", "--output-format", "stream-json", "--disable-slash-commands", "--settings", Self.settings,
            ] + (model.map { ["--model", $0] } ?? []), trace: .gemini) { await $0.first(GeminiStream.conversation, seconds: $1)?.uuidString.lowercased() }
        }
    }
}

/// xAI's Grok CLI.
nonisolated struct GrokEngine: WritingEngine {
    var model: String?

    func stream(_ request: EngineRequest) -> AsyncThrowingStream<String, Error> {
        CLIRunner.stream(tool: "grok", missing: "Grok CLI is not installed.", parse: GrokStream.parse) {
            let session = UUID().uuidString.lowercased()
            return CLICall(input: "", arguments: [
                "--verbatim", "--session-id", session, "--output-format", "streaming-json", "--max-turns", "1",
                // An empty list would mean all tools. The one left is a harmless to-do list, and a request that uses it fails.
                "--tools", "todo_write", "--disallowed-tools", "read_file,list_dir,grep,run_terminal_cmd,search_replace,web_search,web_fetch,search_tool,use_tool,Agent",
                "--no-subagents", "--no-memory", "--no-plan", "--no-auto-update",
            ] + ["Read", "Grep", "Bash", "Edit", "Write", "WebFetch", "MCPTool"].flatMap { ["--deny", $0] }
                + (model.map { ["--model", $0] } ?? []), files: ["--prompt-file": request.combined], trace: .grok) { _, _ in session }
        }
    }
}

private nonisolated extension EngineRequest {
    /// For tools that take no separate instructions.
    var combined: String { system + "\n\nThe user message follows.\n\n" + user }
}

private nonisolated struct CLICall: Sendable {
    var input: String
    var arguments: [String]
    /// Texts by the option that takes them. Arguments are visible to every process on the Mac, so they travel in files.
    var files: [String: String] = [:]
    /// What the tool keeps about this call, and its number, which it may tell only in its output. The second value is how many seconds to wait for it.
    var trace: CLITrace?
    var traceID: (@Sendable (ToolOutput, Double) async -> String?)?

    init(
        input: String, arguments: [String], files: [String: String] = [:],
        trace: CLITrace? = nil, traceID: (@Sendable (ToolOutput, Double) async -> String?)? = nil
    ) {
        self.input = input
        self.arguments = arguments
        self.files = files
        self.trace = trace
        self.traceID = traceID
    }
}

/// A conversation that a tool always saves. M8 Write notes its number first and removes it once the tool has exited, or at the next launch if it could not.
nonisolated enum CLITrace: String, CaseIterable {
    case gemini, grok

    private func note(_ id: String) -> URL? { try? CLITool.workingDirectory().appending(path: "\(id).\(rawValue)") }

    fileprivate func remember(_ id: String) {
        if let note = note(id) { FileManager.default.createFile(atPath: note.path, contents: Data()) }
    }

    fileprivate func remove(_ id: String) async {
        remember(id)
        let isGone = switch self {
        case .gemini: await removeGeminiConversation(id)
        case .grok: removeGrokSession(id)
        }
        if isGone, let note = note(id) { try? FileManager.default.removeItem(at: note) }
    }

    private func removeGeminiConversation(_ id: String) async -> Bool {
        let (answer, succeeded) = await CLITool.ask("agy", input: "", arguments: ["conversations", "clean", "--yes", id], isCleanup: true)
        return succeeded || String(decoding: answer, as: UTF8.self).contains("\(id)\" not found")
    }

    /// In a folder per working directory.
    private func removeGrokSession(_ id: String) -> Bool {
        let home = ProcessInfo.processInfo.environment["GROK_HOME"].map { URL(filePath: $0) } ?? URL.homeDirectory.appending(path: ".grok")
        let folders: [URL]
        do { folders = try FileManager.default.contentsOfDirectory(at: home.appending(path: "sessions"), includingPropertiesForKeys: nil) } catch { return (error as? CocoaError)?.code == .fileReadNoSuchFile }
        let places = folders.map { $0.appending(path: id) }
        for place in places { try? FileManager.default.removeItem(at: place) }
        return !places.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// For what a crash left behind. A note stays until its conversation is certainly gone.
    static func removeLeftovers() async {
        guard let folder = try? CLITool.workingDirectory() else { return }
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            guard let trace = CLITrace(rawValue: file.pathExtension), let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            await trace.remove(id.uuidString.lowercased())
        }
    }
}

/// Reads to the end even when nobody waits for the answer any more, because the start names the conversation to remove.
nonisolated final class ToolOutput: Sendable {
    let chunks: AsyncStream<Data>
    private let head = Mutex((data: Data(), isComplete: false))

    /// Looks through the first 64 KB. The last output can still be on its way when the exit is reported, and a child may keep the output open.
    func first<Value>(_ find: (String) -> Value?, seconds: Double) async -> Value? {
        for _ in 0..<Int(seconds * 10) where !Task.isCancelled {
            let (text, isComplete) = head.withLock { (String(decoding: $0.data, as: UTF8.self), $0.isComplete) }
            for line in text.split(separator: "\n") { if let value = find(String(line)) { return value } }
            if isComplete { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// Whether such a line has come already, or so much that nobody can tell.
    func isPast(_ find: (String) -> Bool) -> Bool {
        let (data, isComplete) = head.withLock { ($0.data, $0.isComplete) }
        return isComplete || String(decoding: data, as: UTF8.self).split(separator: "\n").contains { find(String($0)) }
    }

    init(_ handle: FileHandle) {
        let (chunks, continuation) = AsyncStream<Data>.makeStream()
        self.chunks = chunks
        handle.readabilityHandler = { [self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                head.withLock { $0.isComplete = true }
                return continuation.finish()
            }
            head.withLock {
                if !$0.isComplete { $0.data += data }
                if $0.data.count >= 65_536 { $0.isComplete = true }
            }
            continuation.yield(data)
        }
    }
}

private nonisolated enum CLIRunner {
    static func stream(
        tool: String, missing: String, parse: @escaping @Sendable (String) -> [StreamEvent],
        call: @escaping @Sendable () -> CLICall
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached {
                do {
                    guard let binary = CLITool.find(tool) else { throw EngineError(missing) }
                    var call = call()
                    let folder = try CLITool.workingDirectory()
                    var written: [URL] = []
                    defer { for file in written { try? FileManager.default.removeItem(at: file) } }
                    for (option, text) in call.files {
                        let file = folder.appending(path: "\(UUID().uuidString).txt")
                        written.append(file)
                        guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
                        else { throw EngineError("M8 Write could not write a temporary file.") }
                        call.arguments = [option, file.path] + call.arguments
                    }
                    try await run(binary, tool: tool, call: call, parse: parse) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func run(
        _ binary: URL, tool: String, call: CLICall,
        parse: @Sendable (String) -> [StreamEvent], yield: @Sendable (String) -> Void
    ) async throws {
        let process = Process()
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = binary
        process.arguments = call.arguments
        process.environment = CLITool.environment(for: binary)
        process.currentDirectoryURL = try CLITool.workingDirectory()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let (exit, exited) = AsyncStream<Int32>.makeStream()
        let output = ToolOutput(stdout.fileHandleForReading)
        // Noted while the tool still runs, because M8 Write may not live to see its end.
        let noting = Task.detached {
            if let trace = call.trace, let id = await call.traceID?(output, 60) { trace.remember(id) }
        }
        process.terminationHandler = { process in
            exited.yield(process.terminationStatus)
            exited.finish()
            let group = process.processIdentifier
            Task.detached {
                noting.cancel()
                await noting.value
                if let trace = call.trace, let id = await call.traceID?(output, 2) { await trace.remove(id) }
                CLITool.finished(group)
            }
        }
        let stop: @Sendable () -> Void = {
            guard let find = call.traceID else { return CLITool.stop(process.processIdentifier) }
            Task.detached {
                // A tool stopped before it has told the number leaves its traces behind.
                _ = await find(output, 2)
                CLITool.stop(process.processIdentifier)
            }
        }
        do {
            try Task.checkCancellation()
            try CLITool.start(process, stop: stop)
        } catch {
            noting.cancel()
            throw error
        }

        // A large text can fill the pipe, so writing must not hold up reading.
        let writer = Task.detached {
            try? stdin.fileHandleForWriting.write(contentsOf: Data(call.input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let errors = Task.detached { (try? stderr.fileHandleForReading.readToEnd()) ?? Data() }

        var collector = AnswerCollector()
        // Covers the wait for the exit too: a tool can close its output and keep running.
        let status = try await withTaskCancellationHandler {
            var lines = LineSplitter()
            func read(_ line: String) throws {
                for event in parse(line) {
                    if let answer = collector.add(event) { yield(answer) }
                }
                if let failure = collector.failure { throw EngineError(CLITool.friendly(failure, tool: tool)) }
            }
            do {
                reading: for await chunk in output.chunks {
                    for byte in chunk { if let line = try lines.add(byte) { try read(line) } }
                    // The answer is complete. The tool still tidies up for up to a second, which nobody has to wait for.
                    if collector.isDone { break reading }
                }
                try Task.checkCancellation()
                if let line = try lines.finish() { try read(line) }
            } catch {
                stop()
                throw error
            }
            await writer.value
            if collector.isDone { return Int32(0) }
            for await code in exit { return code }
            return -1
        } onCancel: {
            stop()
        }
        try Task.checkCancellation()
        if process.isRunning {
            Task.detached {
                try? await Task.sleep(for: .seconds(10))
                if process.isRunning { stop() }
            }
        }

        guard status == 0, collector.isDone, !collector.answer.isEmpty else {
            let detail = String(decoding: await errors.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !collector.answer.isEmpty { throw EngineError(StreamMessage.interrupted) }
            throw EngineError(CLITool.friendly(detail.isEmpty ? "\(tool) stopped with code \(status)." : detail, tool: tool))
        }
    }
}
