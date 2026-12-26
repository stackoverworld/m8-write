import Foundation
import M8WriteCore

/// One `claude` that has already started and waits for its only text, because starting takes about a third of the time of a short fix. It leaves by itself when M8 Write is gone, since its input closes then.
actor ClaudeSpare {
    static let shared = ClaudeSpare()

    fileprivate struct Key: Equatable {
        var binary: URL
        var engine: ClaudeEngine
        var system: String
    }

    final class Waiting: @unchecked Sendable {
        fileprivate let key: Key
        fileprivate let process = Process()
        fileprivate let input: FileHandle
        fileprivate let output: ToolOutput
        fileprivate let start = Date.now
        fileprivate let instructions: URL
        /// A tool that has stopped reading blocks whoever writes.
        private let writer = DispatchQueue(label: "claude-spare-input")

        fileprivate init(_ key: Key) throws {
            self.key = key
            let folder = try CLITool.workingDirectory(), stdin = Pipe(), stdout = Pipe()
            instructions = folder.appending(path: "\(UUID().uuidString).txt")
            guard FileManager.default.createFile(atPath: instructions.path, contents: Data(key.system.utf8), attributes: [.posixPermissions: 0o600])
            else { throw EngineError("M8 Write could not write a temporary file.") }
            process.executableURL = key.binary
            // The other Claude Code sessions of the same person can see this one, and must not be able to talk to it.
            process.arguments = ["--system-prompt-file", instructions.path] + key.engine.arguments + ["--input-format", "stream-json", "--settings", #"{"crossSessionInbound":"refuse"}"#]
            process.environment = CLITool.environment(for: key.binary)
            process.currentDirectoryURL = folder
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            input = stdin.fileHandleForWriting
            output = ToolOutput(stdout.fileHandleForReading)
            process.terminationHandler = { [instructions] process in
                try? FileManager.default.removeItem(at: instructions)
                CLITool.finished(process.processIdentifier)
            }
            do { try CLITool.start(process) } catch {
                try? FileManager.default.removeItem(at: instructions)
                throw error
            }
            write(ClaudeStream.greeting)
        }

        fileprivate func write(_ line: String) { writer.async { [input] in try? input.write(contentsOf: Data((line + "\n").utf8)) } }

        fileprivate func leave() {
            writer.async { [input] in try? input.close() }
            Task.detached { [process] in
                try? await Task.sleep(for: .seconds(3))
                if process.isRunning { CLITool.stop(process.processIdentifier) }
            }
        }

        /// Anything it has said unasked would become part of the answer.
        fileprivate var isFresh: Bool {
            process.isRunning && Date.now.timeIntervalSince(start) < ClaudeSpare.age && !output.isPast { ClaudeStream.isConversation(line: $0) }
        }

        /// Never a second time: the first text would stay in its memory.
        func answer(_ text: String, yield: @Sendable (String) -> Void) async throws {
            defer { leave() }
            var collector = AnswerCollector(), lines = LineSplitter()
            func read(_ line: String) throws {
                for event in ClaudeStream.parse(line: line) {
                    if let answer = collector.add(event) { yield(answer) }
                }
                if let failure = collector.failure { throw EngineError(CLITool.friendly(failure, tool: "claude")) }
            }
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                write(ClaudeStream.message(text))
                reading: for await chunk in output.chunks {
                    for byte in chunk { if let line = try lines.add(byte) { try read(line) } }
                    if collector.isDone { break reading }
                }
                try Task.checkCancellation()
            } onCancel: {
                CLITool.stop(process.processIdentifier)
            }
            guard collector.isDone, !collector.answer.isEmpty else { throw EngineError(StreamMessage.interrupted) }
        }
    }

    /// Old ones make way for new ones, in case the sign-in or the tool itself has changed.
    private static let age: TimeInterval = 50 * 60
    /// Without a fix for this long, none waits.
    private static let patience: TimeInterval = 4 * 3600

    private var waiting: Waiting?
    private var lastUse = Date.distantPast
    private var renewing: Task<Void, Never>?

    /// Called when a fix is about to begin or has just ended.
    func prepare(_ engine: ClaudeEngine, system: String) {
        lastUse = .now
        guard let binary = CLITool.find("claude") else { return }
        start(Key(binary: binary, engine: engine, system: system))
    }

    /// `nil` when there is none for exactly this model and these instructions.
    func take(for engine: ClaudeEngine, system: String) -> Waiting? {
        guard let spare = waiting, spare.key.engine == engine, spare.key.system == system else { return nil }
        waiting = nil
        guard spare.isFresh else { spare.leave(); return nil }
        return spare
    }

    private func start(_ key: Key) {
        if let waiting, waiting.key == key, waiting.isFresh { return }
        waiting?.leave()
        waiting = try? Waiting(key)
        renewing?.cancel()
        guard let spare = waiting else { return }
        Task {
            // It has read its instructions by the time it answers the greeting.
            let isReady = await spare.output.first({ ClaudeStream.isReady(line: $0) ? true : nil }, seconds: 15) == true
            try? FileManager.default.removeItem(at: spare.instructions)
            if !isReady, waiting === spare { waiting = nil; spare.leave() }
        }
        renewing = Task {
            let left = Self.patience - Date.now.timeIntervalSince(lastUse)
            try? await Task.sleep(for: .seconds(min(Self.age, max(left, 0))), tolerance: .seconds(60))
            guard !Task.isCancelled, waiting === spare else { return }
            waiting = nil
            spare.leave()
            if Date.now.timeIntervalSince(lastUse) < Self.patience { start(key) }
        }
    }
}
