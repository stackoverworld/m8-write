import Foundation

/// What writes the answer: a built-in engine, or a server known by its address.
public enum EngineID: Hashable, Sendable, Identifiable, RawRepresentable, Codable {
    case local, apple, claude, codex, gemini, grok
    case server(String)

    /// The ones that bring their own sign-in or need none.
    public static let builtIn: [EngineID] = [.claude, .codex, .gemini, .grok, .local, .apple]

    public var id: String { rawValue }

    public var rawValue: String {
        switch self {
        case .local: "local"
        case .apple: "apple"
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        case .grok: "grok"
        case .server(let url): url
        }
    }

    public init?(rawValue: String) {
        if let engine = Self.builtIn.first(where: { $0.rawValue == rawValue }) { self = engine } else if rawValue.contains("://") { self = .server(rawValue) } else { return nil }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let engine = EngineID(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown engine \(raw)")
        }
        self = engine
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum Delivery: String, Codable, CaseIterable, Sendable {
    /// Show the result in the panel first.
    case review
    /// Replace the selection straight away.
    case replace
}

public struct Hotkey: Codable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        // Same bit values as Carbon's cmdKey, shiftKey, optionKey, controlKey.
        public static let command = Modifiers(rawValue: 1 << 8)
        public static let shift = Modifiers(rawValue: 1 << 9)
        public static let option = Modifiers(rawValue: 1 << 11)
        public static let control = Modifiers(rawValue: 1 << 12)
    }

    public var keyCode: UInt32
    public var modifiers: Modifiers

    public init(keyCode: UInt32, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    private static let functionKeys: Set<UInt32> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]

    /// ⌘ with A, C, Q, V, W, X or Z. M8 Write presses ⌘C and ⌘V itself, and taking the others would break every app.
    private static let reservedWithCommand: Set<UInt32> = [0, 8, 12, 9, 13, 7, 6]

    /// Shift alone would swallow ordinary capital letters system-wide.
    public var isUsable: Bool {
        if modifiers == .command, Self.reservedWithCommand.contains(keyCode) { return false }
        return !modifiers.subtracting(.shift).isEmpty || Self.functionKeys.contains(keyCode)
    }

    public var modifierSymbols: [String] {
        var out: [String] = []
        if modifiers.contains(.control) { out.append("⌃") }
        if modifiers.contains(.option) { out.append("⌥") }
        if modifiers.contains(.shift) { out.append("⇧") }
        if modifiers.contains(.command) { out.append("⌘") }
        return out
    }
}

public struct Command: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var icon: String
    public var prompt: String
    public var hotkey: Hotkey?
    public var delivery: Delivery
    /// `nil` follows the default engine.
    public var engine: EngineID?
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(), name: String, icon: String, prompt: String, hotkey: Hotkey? = nil,
        delivery: Delivery = .review, engine: EngineID? = nil, isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.prompt = prompt
        self.hotkey = hotkey
        self.delivery = delivery
        self.engine = engine
        self.isEnabled = isEnabled
    }

    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        id = try saved.decode(UUID.self, forKey: .id)
        name = try saved.decode(String.self, forKey: .name)
        icon = try saved.decode(String.self, forKey: .icon)
        prompt = try saved.decode(String.self, forKey: .prompt)
        hotkey = try saved.decodeIfPresent(Hotkey.self, forKey: .hotkey)
        delivery = try saved.decode(Delivery.self, forKey: .delivery)
        // An engine that no longer exists must not cost a person all their commands.
        engine = try saved.decodeIfPresent(String.self, forKey: .engine).flatMap(EngineID.init)
        isEnabled = try saved.decode(Bool.self, forKey: .isEnabled)
    }
}

extension Command {
    public static let fixID = UUID(uuidString: "6C1F0A52-0001-4B7E-9C11-000000000001")!

    public static let translateID = UUID(uuidString: "6C1F0A52-0001-4B7E-9C11-000000000002")!
    /// Replaced with the language chosen in Settings. Works in any command a person writes too.
    public static let languagePlaceholder = "{language}"

    public static func translate(into language: Language) -> Command {
        // The same language has to keep the same identity while the list is redrawn.
        let code = Array(language.id.utf8.prefix(8)) + Array(repeating: 0, count: max(0, 8 - language.id.utf8.count))
        let id = UUID(uuid: (0x6C, 0x1F, 0x0A, 0x52, 0x00, 0x02, 0x4B, 0x7E, code[0], code[1], code[2], code[3], code[4], code[5], code[6], code[7]))
        return Command(
            id: id, name: "Translate to \(language.name)", icon: "globe",
            prompt: translationPrompt(language.name))
    }

    public static let builtIns: [Command] = [
        Command(
            id: fixID, name: "Fix Text", icon: "checkmark.seal",
            prompt: """
                The author may be writing in a second language. Correct the text so that it says what they mean, the way a native speaker would say it.
                1. Fix spelling, grammar and punctuation.
                2. Check every phrase for sense, even when its grammar is fine, and replace what a native speaker would not say: words that mean something else than intended, false friends, wrong prepositions, unnatural word combinations and literal translations. For example, “take a decision until Friday” means “make a decision by Friday”.
                3. If a word from another language stands in for one the author did not know, replace it, but keep names and technical terms.
                Leave phrases that are already natural exactly as they are, including slang, abbreviations and lower case in casual messages. Keep the tone, the level of formality, the order of ideas and every fact. Where you cannot tell what is meant, keep the author's words.
                """,
            hotkey: Hotkey(keyCode: 3, modifiers: [.control, .option]), delivery: .replace),
        Command(
            name: "Grammar Only", icon: "text.badge.checkmark",
            prompt: "Fix spelling, grammar and punctuation. Change nothing else: keep the wording, tone and style."),
        Command(
            name: "Improve Writing", icon: "wand.and.sparkles",
            prompt: "Rewrite the text so that it is clear and easy to follow. Fix every mistake, cut repetition, and reorder or split sentences where that helps. Keep every fact, the author's voice, the level of formality and roughly the same length."),
        Command(
            name: "Make Shorter", icon: "arrow.down.right.and.arrow.up.left",
            prompt: "Make the text clearly shorter. Drop filler, repetition and asides, and fix mistakes. Keep every fact, name, number, date and request, and the tone."),
        Command(
            name: "Professional", icon: "briefcase",
            prompt: "Rewrite the text for work: clear, polite and confident, without stiff or bureaucratic phrases. Fix mistakes. Keep the meaning, every fact and how strongly things are said."),
        Command(
            name: "Friendly", icon: "face.smiling",
            prompt: "Rewrite the text in a warm, relaxed tone, like a message to a colleague you get on with. Fix mistakes. Keep the meaning and every fact. Do not add emoji or exclamation marks that were not there."),
        Command(
            name: "Simplify", icon: "text.magnifyingglass",
            prompt: "Rewrite the text in plain language that anyone can follow: short sentences and everyday words. Explain a technical term in a few words where it cannot be avoided. Keep the meaning and every fact."),
        Command(
            id: translateID, name: "Translate", icon: "globe",
            prompt: translationPrompt(languagePlaceholder)),
        Command(
            name: "Summarize", icon: "text.line.first.and.arrowtriangle.forward",
            prompt: "Summarize the text in one to three sentences, in the language of the text. Start with the main point, and include any decision, deadline or request."),
        Command(
            name: "Bullet Points", icon: "list.bullet",
            prompt: "Turn the text into a concise bulleted list in the language of the text, one idea per line, each line starting with \"- \". Keep every fact and fix mistakes."),
    ]

    /// Built-in commands of earlier versions, with the name of the one that took over.
    private static let retired: [(name: String, prompt: String, successor: String)] = [
        ("Fix Grammar", "Fix spelling, grammar and punctuation. Change nothing else: keep the wording, tone and style.", "Fix Text"),
        ("Improve Writing", "Improve clarity and flow and fix every mistake. Keep the meaning, the author's voice and roughly the same length.", "Improve Writing"),
        ("Make Shorter", "Make the text shorter. Keep every fact and drop filler words.", "Make Shorter"),
        ("Professional", "Rewrite the text in a professional, polite tone suitable for work. Keep the meaning.", "Professional"),
        ("Friendly", "Rewrite the text in a warm, friendly, natural tone. Keep the meaning.", "Friendly"),
        ("Simplify", "Rewrite the text in plain, simple language that anyone can follow. Keep the meaning.", "Simplify"),
        ("Translate", "Translate the text into natural {language}. Keep the tone.", "Translate"),
        ("Summarize", "Summarize the text in a few sentences, in the language of the text.", "Summarize"),
        ("Bullet Points", "Turn the text into a concise bulleted list, one idea per line, each line starting with \"- \".", "Bullet Points"),
    ]

    /// Raised when `updated` has something new to do.
    public static let currentVersion = 2

    /// Gives commands saved by version 1 the instructions of this version, except those that somebody has edited. Shortcuts and other choices stay. Meant to run once, because later a person can use the old names for something else.
    public static func updated(_ saved: [Command]) -> [Command] {
        var hasStrict = saved.contains { $0.name == "Grammar Only" }
        return saved.flatMap { command -> [Command] in
            guard let old = retired.first(where: { $0.name == command.name && $0.prompt == command.prompt }),
                  let new = builtIns.first(where: { $0.name == old.successor })
            else { return [command] }
            var command = command
            (command.name, command.prompt) = (new.name, new.prompt)
            // The strict version of the first command lives on under its own name.
            guard old.name == "Fix Grammar", !hasStrict else { return [command] }
            hasStrict = true
            return [command] + builtIns.filter { $0.name == "Grammar Only" }
        }
    }

    private static func translationPrompt(_ language: String) -> String {
        "Translate the text into \(language), the way a native speaker would write it: carry over the meaning and tone, not the word order. Mistakes in the original must not show in the translation."
    }
}

public enum CommandSearch {
    /// Prefix matches rank above word-prefix matches, which rank above substrings.
    public static func rank(_ commands: [Command], query: String) -> [Command] {
        let q = fold(query)
        guard !q.isEmpty else { return commands }
        return commands.enumerated()
            .compactMap { index, command -> (Int, Int, Command)? in
                let name = fold(command.name)
                if name.hasPrefix(q) { return (0, index, command) }
                if name.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return (1, index, command) }
                if name.contains(q) { return (2, index, command) }
                return nil
            }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            .map(\.2)
    }

    private static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
