import Foundation

/// What another app shows in its window, as plain lines.
public struct ScreenText: Equatable, Sendable {
    public var app: String
    public var title: String
    public var text: String

    public init(app: String, title: String, text: String) {
        (self.app, self.title, self.text) = (app, title, text)
    }

    /// The part that goes to the model. Text from the window cannot end it early.
    var block: String {
        func safe(_ text: String) -> String { text.replacing(/<(?=\/?screen)/.ignoresCase(), with: "‹") }
        let place = [app, title].filter { !$0.isEmpty }.joined(separator: ", ")
        return "<screen>\nWindow: \(safe(place.replacing("\n", with: " ")))\n\(safe(text))\n</screen>"
    }
}

/// Collects the lines of a window from its end, because the newest message and the field that is being filled in are there.
public struct ScreenLines: Sendable {
    private var lines: [String] = []
    private var length = 0
    private let limit: Int

    public init(limit: Int = 9000) { self.limit = limit }

    public var isFull: Bool { length >= limit }
    /// Letters and digits only, so that icons and dots do not pass for a text.
    public var letters: Int { lines.reduce(0) { $0 + $1.count { $0.isLetter || $0.isNumber } } }

    /// Adds what stands above everything so far.
    public mutating func add(_ text: String) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !isFull, line != lines.last else { return }
        let kept = String(line.suffix(limit - length))
        lines.append(kept)
        length += kept.count + 1
    }

    public var text: String { lines.reversed().joined(separator: "\n") }
}

public enum Replies {
    public static let instruction = """
        Write three different replies that the author could send next in this conversation. Make them differ in what they say, not only in wording: for example a warm one, a short one and one that asks a useful question. Each must be ready to send. Write nothing else, and separate the replies with a line of three hyphens, exactly in this form:

        first reply
        ---
        second reply
        ---
        third reply
        """

    public static func parse(_ answer: String) -> [String] {
        func trimmed(_ parts: [Substring]) -> [String] { parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
        var parts = trimmed(answer.split(separator: /\n?[ \t]*---+[ \t]*(\n|$)/))
        // Some models leave the line out. Exactly three paragraphs are then the three replies.
        if parts.count == 1 {
            let paragraphs = trimmed(parts[0].split(separator: /\n[ \t]*\n\s*/))
            if paragraphs.count == 3 { parts = paragraphs }
        }
        var seen = Set<String>()
        return Array(parts.filter { seen.insert($0).inserted }.prefix(5))
    }
}
