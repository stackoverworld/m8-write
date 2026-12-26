import AppKit
import M8WriteCore
import Observation
import SwiftUI

/// One pass from selection to result. Drives both the panel and the in-place pill.
@Observable
final class Assistant {
    enum Phase: Equatable { case palette, working, choosing, done, failed }

    struct Job: Equatable {
        var name: String
        var icon: String
        var instruction: String
        var engine: EngineID
        var source: String
        /// Writing from scratch instead of editing a selection.
        var isCompose: Bool
        /// Reads the window in front first. The text stays with the job, so another try or model sees the same.
        var usesScreen = false
        var screen: ScreenText?
        /// The answer holds several replies to choose from.
        var isReplies = false
        /// Set when this job asks for a different model than the one chosen in Settings.
        var modelID: String?
        /// The exact model, noted at the start because Settings can change later.
        var model = ""
        var effort: Effort?
    }

    struct Version: Equatable {
        var text: String
        var job: Job
        var seconds: Double
    }

    /// A second model working on the same text, shown next to the result.
    struct Rival: Equatable {
        var job: Job
        var output = ""
        var error: String?
        /// Its place among the versions, once it is finished.
        var version: Int?
        var isWorking: Bool { version == nil && error == nil }
    }

    enum Row: Identifiable, Equatable {
        case command(Command)
        case custom(String)
        case replies
        var id: String {
            switch self {
            case .command(let c): c.id.uuidString
            case .custom: "custom"
            case .replies: "replies"
            }
        }
    }

    private(set) var phase: Phase = .palette
    private(set) var selection = CapturedSelection(text: "")
    private(set) var job: Job?
    private(set) var output = ""
    private(set) var diff: TextDiff?
    private(set) var errorMessage: String?
    private(set) var versions: [Version] = []
    private(set) var versionIndex = 0
    private(set) var justCopied = false
    private(set) var replies: [String] = []
    var replyIndex = 0
    private(set) var rival: Rival?
    /// The version that was on screen when the comparison began.
    private(set) var rivalled = 0

    var query = "" { didSet { if query != oldValue { highlighted = 0 } } }
    var highlighted = 0
    var followUp = ""
    var showsChanges = Settings.shared.showsChanges
    /// Drives the appear and disappear animation of the panel.
    var isPresented = false
    /// How far the single card stands from the left edge of the wider space that a comparison needs.
    var inset: CGFloat = 0

    #if DEBUG
    static var engineOverride: (any WritingEngine)?
    #endif

    @ObservationIgnored private var restingPointer = CGPoint.zero
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var rivalRun: Task<Void, Never>?
    @ObservationIgnored var dismiss: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}

    /// The app whose window can be read, as it is called.
    var screenApp: String? { ScreenReader.canRead(selection.app) ? selection.app?.localizedName : nil }
    var usesScreen: Bool { Settings.shared.usesScreen && screenApp != nil }

    /// Stands in the menus that send the same request to another model.
    var screenNote: String? { job?.usesScreen == true ? "The text of the \(screenApp ?? "") window goes along" : nil }

    var hasText: Bool { !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canShowDiff: Bool { diff.map { $0.changeCount > 0 && $0.isReadable } ?? false }

    var rows: [Row] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let custom: [Row] = typed.isEmpty ? [] : [.custom(typed)]
        guard hasText else { return typed.isEmpty && screenApp != nil ? [.replies] : custom }
        let languages = Language.search(typed).prefix(3).map { Row.command(.translate(into: $0)) }
        return CommandSearch.rank(CommandStore.shared.enabled, query: typed).map(Row.command) + languages + custom
    }

    /// The engine that would handle the highlighted row, which can differ from the default one.
    var engineForHighlightedRow: EngineID {
        guard rows.indices.contains(highlighted), case .command(let command) = rows[highlighted] else { return Settings.shared.engine }
        return command.engine ?? Settings.shared.engine
    }

    // MARK: Panel flow

    func begin(with selection: CapturedSelection) {
        cancel()
        self.selection = selection
        restingPointer = NSEvent.mouseLocation
        phase = .palette
        query = ""
        highlighted = 0
        followUp = ""
        job = nil
        resetResult()
        showsChanges = Settings.shared.showsChanges
        if engineForHighlightedRow == .codex { CodexServer.warmUp() }
    }

    func show(error: Error) {
        cancel()
        job = nil
        errorMessage = error.localizedDescription
        phase = .failed
    }

    /// The list can appear or scroll under a resting pointer, which must not change the choice.
    func hover(_ index: Int) {
        guard NSEvent.mouseLocation != restingPointer else { return }
        highlighted = index
    }

    func hoverReply(_ index: Int) {
        guard NSEvent.mouseLocation != restingPointer else { return }
        replyIndex = index
    }

    func moveHighlight(by step: Int) {
        guard !rows.isEmpty else { return }
        restingPointer = NSEvent.mouseLocation
        highlighted = (highlighted + step + rows.count) % rows.count
    }

    func runHighlighted() {
        guard rows.indices.contains(highlighted) else { return }
        choose(rows[highlighted])
    }

    func choose(_ row: Row) {
        switch row {
        case .command(let command): start(command)
        case .custom(let text): startCustom(text)
        case .replies:
            start(Job(
                name: "Suggested Replies", icon: "text.bubble", instruction: Replies.instruction, engine: Settings.shared.engine, source: "",
                isCompose: true, usesScreen: true, isReplies: true))
        }
    }

    func sendsScreen(_ row: Row) -> Bool {
        switch row {
        case .replies: true
        case .custom: usesScreen
        case .command: false
        }
    }

    func moveReply(by step: Int) {
        guard !replies.isEmpty else { return }
        restingPointer = NSEvent.mouseLocation
        replyIndex = (replyIndex + step + replies.count) % replies.count
    }

    /// The reply becomes an ordinary result, which can still be changed.
    func pickReply(_ index: Int) {
        guard phase == .choosing, replies.indices.contains(index), let last = versions.last else { return }
        var job = last.job
        replyIndex = index
        (job.isReplies, job.name, job.instruction) = (false, "Reply", "Write one reply that the author could send next in this conversation.")
        versions = [Version(text: replies[index], job: job, seconds: last.seconds)]
        phase = .done
        showVersion(0)
    }

    func start(_ command: Command) {
        start(Self.job(for: command, text: selection.text))
    }

    func startCustom(_ text: String) {
        start(Job(
            name: text, icon: hasText ? "text.cursor" : "square.and.pencil", instruction: text,
            engine: Settings.shared.engine, source: selection.text, isCompose: !hasText, usesScreen: usesScreen))
    }

    func submitFollowUp() {
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .done, !text.isEmpty, let job else { return }
        followUp = ""
        start(Job(name: text, icon: "arrow.turn.down.right", instruction: text, engine: job.engine, source: output, isCompose: false, usesScreen: job.usesScreen, screen: job.screen, modelID: job.modelID),
              keepsVersions: true)
    }

    func retry(with engine: EngineID? = nil) {
        guard var job else { return }
        if let engine { (job.engine, job.modelID) = (engine, nil) }
        start(job, keepsVersions: !versions.isEmpty && !job.isReplies)
    }

    func showVersion(_ index: Int) {
        guard phase == .done, versions.indices.contains(index) else { return }
        versionIndex = index
        output = versions[index].text
        job = versions[index].job
        diff = changes(in: output)
    }

    private func changes(in text: String) -> TextDiff? {
        hasText ? TextDiff(from: selection.text.trimmingCharacters(in: .whitespacesAndNewlines), to: text) : nil
    }

    // MARK: Comparing

    func compare(with engine: EngineID, model: String?, byHand: Bool = true) {
        guard phase == .done, var job = job else { return }
        endComparison()
        job.engine = engine
        job.modelID = model
        job.model = Settings.shared.modelName(of: engine, model: model)
        job.effort = Settings.shared.effort(of: engine, model: model)
        rivalled = versionIndex
        rival = Rival(job: job)
        if byHand { Settings.shared.rival = Settings.Rival(engine: engine, model: model) }
        rivalRun = Task {
            do {
                try Task.checkCancellation()
                let start = ContinuousClock.now
                var answer = ""
                for try await text in Self.answers(for: job) {
                    try Task.checkCancellation()
                    answer = text
                    rival?.output = text
                }
                try Task.checkCancellation()
                guard !answer.isEmpty else { throw EngineError("The model returned an empty answer.") }
                versions.append(Version(text: answer, job: Self.settled(job), seconds: (ContinuousClock.now - start) / .seconds(1)))
                rival?.job.effort = versions.last?.job.effort
                rival?.version = versions.count - 1
                Self.remember(job, answer)
            } catch {
                if !Task.isCancelled { rival?.error = error.localizedDescription }
            }
        }
    }

    /// Repeats the last choice made by hand, or takes the first other model there is. A text that has not been to the cloud stays on this Mac: only a pick from the menu, for this very text, may send it out. Local servers do not count as this Mac, because they can offer cloud models. The text of a window belongs to other people too, so it goes only to services that already have it. One server can pass its models on to different companies, so it does not count as one service.
    func compare() {
        guard phase == .done, let job else { return }
        let settings = Settings.shared, mayLeave = versions.allSatisfy { settings.destination(of: $0.job.engine) == .cloud }
        let known = Set(versions.map(\.job.engine).filter { if case .server = $0 { false } else { true } })
        let offers = settings.rivals(for: job).filter { settings.destination(of: $0.engine) == .thisMac || (job.usesScreen ? known.contains($0.engine) : mayLeave) }
        guard let rival = offers.first(where: { $0 == settings.rival }) ?? offers.first else { return NSSound.beep() }
        compare(with: rival.engine, model: rival.model, byHand: false)
    }

    /// Keeps the version that is picked. The other one stays among the versions.
    func endComparison() {
        stopRival()
        rival = nil
    }

    /// The choice is made, so the other model need not finish.
    func stopRival() {
        rivalRun?.cancel()
        rivalRun = nil
    }

    func pick(_ version: Int?) {
        guard rival != nil, let version else { return }
        showVersion(version)
    }

    func changes(ofVersion index: Int) -> TextDiff? {
        versions.indices.contains(index) ? changes(in: versions[index].text) : nil
    }

    /// Leaves a running or failed request and goes back to the last good result, or to the command list.
    func stop() {
        cancel()
        errorMessage = nil
        if job?.isReplies == true, !replies.isEmpty {
            // The suggestions are still those of the model that wrote them.
            job = versions.last?.job
            phase = .choosing
        } else if !versions.isEmpty, job?.isReplies != true {
            phase = .done
            showVersion(versionIndex)
        } else {
            phase = .palette
        }
    }

    func cancel() {
        endComparison()
        run?.cancel()
        run = nil
    }

    func copyResult() {
        guard phase == .done else { return }
        Clipboard.copy(output)
        justCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            justCopied = false
        }
    }

    private static func job(for command: Command, text: String) -> Job {
        let engine = command.engine ?? Settings.shared.engine
        var name = command.name, prompt = command.prompt
        if prompt.contains(Command.languagePlaceholder) {
            let language = Settings.shared.translationTarget(for: text).name
            prompt = prompt.replacing(Command.languagePlaceholder, with: language)
            if command.id == Command.translateID, name == "Translate" { name = "Translate to \(language)" }
        }
        return Job(name: name, icon: command.icon, instruction: prompt, engine: engine, source: text, isCompose: false, model: engine.modelName)
    }

    private func start(_ job: Job, keepsVersions: Bool = false) {
        var job = job
        job.model = Settings.shared.modelName(of: job.engine, model: job.modelID)
        job.effort = Settings.shared.effort(of: job.engine, model: job.modelID)
        cancel()
        // Suggestions stay until better ones arrive.
        if !keepsVersions, !(job.isReplies && !replies.isEmpty) { resetResult() }
        self.job = job
        output = ""
        diff = nil
        errorMessage = nil
        phase = .working
        run = Task {
            var job = job
            do {
                try Task.checkCancellation()
                let start = ContinuousClock.now
                if job.usesScreen, job.screen == nil, let app = selection.app {
                    job.screen = try await ScreenReader.read(app, window: selection.window)
                    try Task.checkCancellation()
                    self.job?.screen = job.screen
                }
                var answer = ""
                for try await text in Self.answers(for: job) {
                    // A cancelled run can still have a piece waiting, and must not write over what replaced it.
                    try Task.checkCancellation()
                    answer = text
                    if !job.isReplies { output = text }
                }
                try Task.checkCancellation()
                guard !answer.isEmpty else { throw EngineError("The model returned an empty answer.") }
                let version = Version(text: answer, job: Self.settled(job), seconds: (ContinuousClock.now - start) / .seconds(1))
                if job.isReplies {
                    let found = Replies.parse(answer)
                    guard !found.isEmpty else { throw EngineError("The model returned an empty answer.") }
                    (replies, replyIndex, versions) = (found, 0, [version])
                    restingPointer = NSEvent.mouseLocation
                    phase = .choosing
                    return
                }
                versions.append(version)
                phase = .done
                showVersion(versions.count - 1)
                Self.remember(job, answer)
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                phase = .failed
            }
        }
    }

    /// An answer can repeat what was in the window, and that must not stay on the disk.
    private static func remember(_ job: Job, _ answer: String) {
        guard !job.usesScreen else { return }
        HistoryStore.shared.add(HistoryEntry(command: job.name, icon: job.icon, original: job.source, result: answer, model: job.model))
    }

    private func resetResult() {
        output = ""
        diff = nil
        errorMessage = nil
        versions = []
        versionIndex = 0
        justCopied = false
        replies = []
    }

    /// Some models turn out to have no setting for thinking, and then the result must not claim a level.
    private static func settled(_ job: Job) -> Job {
        var job = job
        if Settings.shared.effort(of: job.engine, model: job.modelID) == nil { job.effort = nil }
        return job
    }

    /// Cleaned text so far, ready to show. The last element is the finished answer.
    private static func answers(for job: Job) -> AsyncThrowingStream<String, Error> {
        let context = Settings.shared.personalContext
        let request = job.isCompose
            ? Prompt.compose(instruction: job.instruction, personalContext: context, screen: job.screen)
            : Prompt.edit(text: job.source, instruction: job.instruction, personalContext: context, screen: job.screen)
        var engine = Settings.shared.makeEngine(job.engine, model: job.modelID)
        #if DEBUG
        if let override = engineOverride { engine = override }
        #endif
        let raw = engine.stream(request)
        var lastActivity = ContinuousClock.now
        Activity.begin()
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var last = ""
                    for try await text in raw {
                        last = text
                        lastActivity = .now
                        continuation.yield(OutputCleaner.preview(text, original: job.source))
                    }
                    try Task.checkCancellation()
                    guard !OutputCleaner.isUnfinished(last, original: job.source) else { throw EngineError(StreamMessage.interrupted) }
                    continuation.yield(OutputCleaner.clean(last, original: job.source))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            let watchdog = Task {
                while !Task.isCancelled, ContinuousClock.now - lastActivity < patience { try? await Task.sleep(for: .seconds(1)) }
                if !Task.isCancelled { continuation.finish(throwing: EngineError("The model has not answered for two minutes. Try again or choose another engine.")) }
            }
            continuation.onTermination = { _ in
                task.cancel()
                watchdog.cancel()
                Task { @MainActor in Activity.end() }
            }
        }
    }

    private static let patience = Duration.seconds(120)

    // MARK: In place

    /// Claude Code starts slowly, so one is kept ready for the command that is used most and that nobody wants to wait for.
    static func prepareFix() {
        guard let command = CommandStore.shared.commands.first(where: { $0.id == Command.fixID }) else { return }
        let job = job(for: command, text: "")
        // Making another engine can ask the Keychain for a key.
        guard job.engine == .claude, let engine = Settings.shared.makeEngine(job.engine, model: job.modelID) as? ClaudeEngine else { return }
        let system = Prompt.edit(text: "", instruction: job.instruction, personalContext: Settings.shared.personalContext).system
        Task { await ClaudeSpare.shared.prepare(engine, system: system) }
    }

    /// Runs a command without the panel and returns the finished text.
    static func result(of command: Command, for text: String) async throws -> String {
        let job = job(for: command, text: text)
        defer { if command.id == Command.fixID { prepareFix() } }
        try Task.checkCancellation()
        var last = ""
        for try await part in answers(for: job) { last = part }
        try Task.checkCancellation()
        guard !last.isEmpty else { throw EngineError("The model returned an empty answer.") }
        HistoryStore.shared.add(HistoryEntry(command: job.name, icon: job.icon, original: text, result: last, model: job.model))
        return OutputCleaner.matchEdges(last, original: text)
    }
}

/// Counts the requests that are running, so the menu bar icon can show them.
enum Activity {
    static var onChange: ((Bool) -> Void)?
    private static var count = 0
    static var isWorking: Bool { count > 0 }

    static func begin() {
        count += 1
        onChange?(true)
    }

    static func end() {
        count = max(0, count - 1)
        onChange?(count > 0)
    }
}
