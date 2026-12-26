import Foundation

public struct Language: Hashable, Identifiable, Sendable {
    /// Language code with a script where it matters, such as `zh-Hans`.
    public let id: String
    public let name: String
    public let nativeName: String

    private init(_ id: String) {
        self.id = id
        name = Locale(identifier: "en").localizedString(forIdentifier: id) ?? id
        nativeName = Locale(identifier: id).localizedString(forIdentifier: id) ?? name
    }

    public static let all: [Language] = [
        "ar", "hy", "az", "eu", "be", "bn", "bg", "ca", "zh-Hans", "zh-Hant", "hr", "cs", "da", "nl", "en", "et", "fil", "fi", "fr",
        "gl", "ka", "de", "el", "gu", "he", "hi", "hu", "is", "id", "ga", "it", "ja", "kn", "kk", "ko", "lv", "lt", "mk", "ms", "ml",
        "mr", "nb", "fa", "pl", "pt", "pa", "ro", "ru", "sr", "sk", "sl", "es", "sw", "sv", "ta", "te", "th", "tr", "uk", "ur", "uz", "vi",
    ].map(Language.init).sorted { $0.name < $1.name }

    public static func named(_ id: String) -> Language? { all.first { $0.id == id } }

    /// The entry for a system language such as `pt-BR` or `zh-Hant-TW`.
    public static func matching(system identifier: String) -> Language? {
        let language = Locale.Language(identifier: identifier)
        guard let code = language.languageCode?.identifier else { return nil }
        if let exact = named(code) { return exact }
        guard let script = language.script?.identifier ?? Locale.Language(identifier: language.maximalIdentifier).script?.identifier
        else { return nil }
        return named("\(code)-\(script)")
    }

    /// What to translate into, and what to use instead for text that is already in that language.
    public static func defaultPair(preferred: [String]) -> (Language, Language) {
        var known: [Language] = []
        for language in preferred.compactMap(matching(system:)) where !known.contains(language) { known.append(language) }
        let first = known.first ?? named("en")!
        let second = known.dropFirst().first ?? named(first.id == "en" ? "es" : "en")!
        return (first, second)
    }

    /// Finds languages by their English or own name, so both "ger" and "deu" lead to German.
    public static func search(_ query: String) -> [Language] {
        var q = fold(query)
        for prefix in ["translate to ", "translate into ", "to "] where q.hasPrefix(prefix) { q = String(q.dropFirst(prefix.count)); break }
        // Some full names are only two characters long, such as हिन्दी.
        let exact = all.filter { fold($0.name) == q || fold($0.nativeName) == q }
        if !exact.isEmpty { return exact }
        guard q.count >= 3 || (q.count >= 2 && q.unicodeScalars.contains { $0.value > 0x2E80 }) else { return [] }
        return all.filter { fold($0.name).hasPrefix(q) || fold($0.nativeName).hasPrefix(q) }
    }

    private static func fold(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

public enum Script {
    /// Chinese, Japanese, Thai and similar scripts write words without spaces between them.
    static func isSpaceless(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return switch v {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true
        default: false
        }
    }

    public static func isRightToLeft(_ text: String) -> Bool {
        guard let v = text.first(where: \.isLetter)?.unicodeScalars.first?.value else { return false }
        return switch v {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: true
        default: false
        }
    }

    public static func wordCount(_ text: String) -> Int {
        guard text.contains(where: isSpaceless) else { return text.split(whereSeparator: \.isWhitespace).count }
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
        return count
    }
}
