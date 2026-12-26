import Foundation

/// How a letter looks, as far as M8 Write carries it over to the corrected text.
public struct TextStyle: Hashable, Sendable {
    public var isBold = false, isItalic = false, isUnderlined = false, isStruck = false, isCode = false
    public var link: String?

    public init(isBold: Bool = false, isItalic: Bool = false, isUnderlined: Bool = false, isStruck: Bool = false, isCode: Bool = false, link: String? = nil) {
        (self.isBold, self.isItalic, self.isUnderlined, self.isStruck, self.isCode, self.link) = (isBold, isItalic, isUnderlined, isStruck, isCode, link)
    }

    /// How many styles are on.
    public var weight: Int { [isBold, isItalic, isUnderlined, isStruck, isCode, link != nil].count { $0 } }
}

/// Finds for every letter of a corrected text the letter of the original whose look it takes over.
public enum StyleMap {
    /// Offsets of characters. `nil` when the texts are too different to say which word came from which.
    /// - Parameter weight: How strongly a letter of the original is styled. In doubt the plainer look wins, because a wrong bold word is worse than a lost one.
    public static func sources(from old: String, to new: String, isUniform: Bool, weight: (Int) -> Int) -> [Int]? {
        let count = old.count
        guard count > 0 else { return nil }
        // A space can have any look, so a letter is asked.
        if isUniform { return Array(repeating: old.enumerated().first { !$0.element.isWhitespace }?.offset ?? 0, count: new.count) }
        let diff = TextDiff(from: old, to: new)
        guard diff.similarity >= 0.35 else { return nil }

        var out: [Int] = []
        out.reserveCapacity(new.count)
        var position = 0
        /// Where the text stands that the next addition replaces.
        var replaced: Range<Int>?
        var letters: [Character]?
        for segment in diff.segments {
            let length = segment.text.count
            switch segment.kind {
            case .same:
                out += position..<(position + length)
                position += length
                replaced = nil
            case .removed:
                replaced = position..<(position + length)
                position += length
            case .added:
                guard let range = replaced, !range.isEmpty else {
                    let before = max(0, position - 1), after = min(count - 1, position)
                    out += Array(repeating: position == 0 ? after : weight(before) <= weight(after) ? before : after, count: length)
                    continue
                }
                letters = letters ?? Array(old)
                let from = words(letters![range]), added = Array(segment.text), to = words(added[...])
                if from.count == to.count, !from.isEmpty {
                    // Word for word, and the space between two words from the old space.
                    let ends = to.map { word in (added[word].lastIndex { $0.isLetter || $0.isNumber } ?? word.upperBound) + 1 }
                    var next = 0
                    for offset in 0..<length {
                        while next < to.count, offset >= to[next].upperBound { next += 1 }
                        if next < to.count, to[next].contains(offset) {
                            let word = from[next], after = word.upperBound
                            // A comma or a full stop that the old word did not have goes with the plainer side.
                            let isNewMark = offset >= ends[next] && letters![after - 1].isLetter && after < count
                            out.append(isNewMark && weight(after) < weight(word.lowerBound) ? after : word.lowerBound)
                        } else if next > 0, next < to.count {
                            out.append(from[next - 1].upperBound)
                        } else {
                            // At either end, with the plainer side.
                            let word = next > 0 ? from[next - 1].lowerBound : from[0].lowerBound, outside = next > 0 ? range.upperBound : range.lowerBound - 1
                            out.append((0..<count).contains(outside) && weight(outside) < weight(word) ? outside : word)
                        }
                    }
                } else {
                    out += Array(repeating: range.min { weight($0) < weight($1) }!, count: length)
                }
                replaced = nil
            }
        }
        return out.count == new.count ? out : nil
    }

    /// Chinese and its like put no spaces between words, so there every character counts as one.
    private static func words(_ letters: ArraySlice<Character>) -> [Range<Int>] {
        var out: [Range<Int>] = [], start: Int?
        for index in letters.indices {
            let isAlone = Script.isSpaceless(letters[index])
            // A mark belongs to the character before it.
            if start == nil, let last = out.last, last.upperBound == index, letters[index].isPunctuation {
                out[out.count - 1] = last.lowerBound..<(index + 1)
                continue
            }
            if isAlone || letters[index].isWhitespace {
                if let first = start { out.append(first..<index); start = nil }
                if isAlone { out.append(index..<(index + 1)) }
            } else if start == nil { start = index }
        }
        if let start { out.append(start..<letters.endIndex) }
        return out
    }
}

/// The styles in a piece of copied HTML. It never loads anything, unlike the reader in AppKit, which can fetch pictures from the web.
public struct StyledHTML: Sendable {
    private var letters: [Character] = []
    private var styles: [TextStyle] = []
    /// For every letter the number of its paragraph, 0 outside of one.
    private var places: [Int] = []
    private var paragraphs = 0
    private var hasDivs = false

    /// `nil` when the HTML holds a structure that plain lines would destroy without a trace, such as a list or a table.
    public init?(_ html: String) {
        struct Open { var tag: String, style: TextStyle }
        var stack: [Open] = []
        var rest = Substring(html)
        while let next = rest.first {
            guard next == "<" else {
                let end = rest.firstIndex(of: "<") ?? rest.endIndex
                let style = stack.last?.style ?? TextStyle()
                for letter in Self.decode(rest[..<end]) where !letter.isWhitespace {
                    letters.append(letter)
                    styles.append(style)
                    places.append(stack.contains { $0.tag == "p" } ? paragraphs : 0)
                }
                rest = rest[end...]
                continue
            }
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { return nil }
                rest = rest[end.upperBound...]
                continue
            }
            guard let end = Self.tagEnd(rest) else { return nil }
            let inside = rest[rest.index(after: rest.startIndex)..<end]
            rest = rest[rest.index(after: end)...]
            let isClosing = inside.hasPrefix("/")
            let tag = inside.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == ":" }.lowercased()
            if isClosing {
                if let index = stack.lastIndex(where: { $0.tag == tag }) { stack.removeSubrange(index...) }
                continue
            }
            switch tag {
            case "ul", "ol", "li", "table", "pre", "blockquote", "img", "hr", "h1", "h2", "h3", "h4", "h5", "h6": return nil
            case "style", "script", "title":
                guard let close = rest.range(of: "</\(tag)", options: .caseInsensitive) else { return nil }
                rest = rest[close.lowerBound...]
                continue
            case "br", "meta", "link", "input", "wbr", "": continue
            case "p": paragraphs += 1
            case "div": hasDivs = true
            default: break
            }
            guard !inside.hasSuffix("/") else { continue }
            stack.append(Open(tag: tag, style: Self.style(of: tag, inside, in: stack.last?.style ?? TextStyle())))
        }
    }

    /// The styles for every letter of the plain text, or `nil` when the two do not say the same.
    func styles(for text: String) -> [TextStyle]? {
        var out: [TextStyle] = [], next = 0
        for letter in text {
            guard !letter.isWhitespace else { out.append(TextStyle()); continue }
            guard next < letters.count, letters[next] == letter else { return nil }
            out.append(styles[next])
            next += 1
        }
        guard next == letters.count else { return nil }
        return Self.joinSpaces(out, in: text)
    }

    /// A space belongs to a style only when both words around it do.
    private static func joinSpaces(_ styles: [TextStyle], in text: String) -> [TextStyle] {
        var out = styles, before: TextStyle?, open: [Int] = []
        for (index, letter) in text.enumerated() {
            if letter.isWhitespace { open.append(index); continue }
            if before == styles[index] { for space in open { out[space] = styles[index] } }
            open = []
            before = styles[index]
        }
        return out
    }

    /// The new text as HTML that has only the styles, so that it takes font, size and colour from where it is pasted. `nil` when its lines cannot be told apart safely.
    public func html(_ text: String, over original: String) -> String? {
        guard !text.contains("\t"), let old = self.styles(for: original), old.contains(where: { $0.weight > 0 }) else { return nil }
        let isUniform = Set(zip(original, old).lazy.filter { !$0.0.isWhitespace }.map(\.1)).count == 1
        guard let map = StyleMap.sources(from: original, to: text, isUniform: isUniform, weight: { old[$0].weight }) else { return nil }
        let styles = map.map { old[$0] }, letters = Array(text)
        var lines: [String] = [""]
        var current = TextStyle(), run = ""
        func flush() {
            if !run.isEmpty { lines[lines.count - 1] += Self.wrap(run, in: current) }
            run = ""
        }
        for (index, letter) in letters.enumerated() {
            if letter.isNewline { flush(); lines.append(""); continue }
            if styles[index] != current { flush(); current = styles[index] }
            // HTML drops spaces at the edges of a line and all but one of several.
            let isLoose = letter == " " && (index == 0 || index == letters.count - 1 || letters[index - 1].isWhitespace || letters[index + 1].isNewline)
            run.append(isLoose ? "\u{A0}" : letter)
        }
        flush()
        let head = "<meta charset=\"utf-8\">"
        guard lines.count > 1 else { return head + lines[0] }
        guard paragraphs > 1 else {
            return head + (hasDivs ? lines.map { "<div>\($0.isEmpty ? "<br>" : $0)</div>" }.joined() : lines.joined(separator: "<br>"))
        }
        // Apps copy one or two line breaks between paragraphs, and a paragraph can have breaks of its own. The first letter of each old line tells which is which.
        let before = original.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.map(\.isEmpty) == before.map(\.isEmpty), Set(places) == Set(1...paragraphs) else { return nil }
        var body = "", letter = 0, place = 0, breaks = 0
        for (line, old) in zip(lines, before) {
            let count = old.count { !$0.isWhitespace }
            guard count > 0 else {
                guard line.isEmpty else { return nil }
                breaks += 1
                continue
            }
            if places[letter] == place {
                body += String(repeating: "<br>", count: breaks)
            } else {
                body += place == 0 ? "<p>" : "</p><p>"
                place = places[letter]
            }
            body += line
            letter += count
            breaks = 1
        }
        return head + body + "</p>"
    }

    private static func wrap(_ text: String, in style: TextStyle) -> String {
        var out = escape(text)
        if style.isCode { out = "<code>\(out)</code>" }
        if style.isStruck { out = "<s>\(out)</s>" }
        if style.isUnderlined { out = "<u>\(out)</u>" }
        if style.isItalic { out = "<i>\(out)</i>" }
        if style.isBold { out = "<b>\(out)</b>" }
        if let link = style.link { out = "<a href=\"\(escape(link))\">\(out)</a>" }
        return out
    }

    private static func escape(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;").replacing("\u{A0}", with: "&nbsp;")
    }

    /// The end of a tag. A ">" inside a quoted value does not count.
    private static func tagEnd(_ text: Substring) -> Substring.Index? {
        var quote: Character?
        for index in text.indices {
            let letter = text[index]
            if let open = quote { if letter == open { quote = nil } } else if letter == "\"" || letter == "'" { quote = letter } else if letter == ">" { return index }
        }
        return nil
    }

    private static func attribute(_ name: String, in tag: Substring) -> String? {
        var rest = tag.drop { !$0.isWhitespace }
        while true {
            rest = rest.drop { $0.isWhitespace || $0 == "/" }
            guard !rest.isEmpty else { return nil }
            let key = rest.prefix { !$0.isWhitespace && $0 != "=" }
            rest = rest[key.endIndex...].drop(while: \.isWhitespace)
            guard rest.first == "=" else {
                if key.isEmpty { return nil }
                continue
            }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            let value: Substring
            if let quote = rest.first, quote == "\"" || quote == "'" {
                value = rest.dropFirst().prefix { $0 != quote }
                rest = rest[value.endIndex...].dropFirst()
            } else {
                value = rest.prefix { !$0.isWhitespace }
                rest = rest[value.endIndex...]
            }
            if key.lowercased() == name { return decode(value) }
        }
    }

    private static func style(of tag: String, _ inside: Substring, in parent: TextStyle) -> TextStyle {
        var style = parent
        switch tag {
        case "b", "strong": style.isBold = true
        case "i", "em": style.isItalic = true
        case "u", "ins": style.isUnderlined = true
        case "s", "strike", "del": style.isStruck = true
        case "code", "tt": style.isCode = true
        case "a":
            // The clipboard can come from any page, and a link such as "javascript:" would run in the next one.
            let link = attribute("href", in: inside)?.trimmingCharacters(in: .whitespacesAndNewlines)
            style.link = ["https:", "http:", "mailto:", "tel:"].contains { link?.lowercased().hasPrefix($0) == true } ? link : nil
        default: break
        }
        for rule in (attribute("style", in: inside) ?? "").lowercased().split(separator: ";") {
            let parts = rule.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            // Google Docs wraps everything in <b style="font-weight:normal">.
            case "font-weight": style.isBold = parts[1].hasPrefix("bold") || (Int(parts[1].prefix { $0.isNumber }) ?? 0) >= 600
            case "font-style": style.isItalic = parts[1].hasPrefix("italic") || parts[1].hasPrefix("oblique")
            case "text-decoration", "text-decoration-line":
                if parts[1].contains("underline") { style.isUnderlined = true }
                if parts[1].contains("line-through") { style.isStruck = true }
            default: break
            }
        }
        // Links are underlined anyway.
        if style.link != nil { style.isUnderlined = false }
        return style
    }

    private static let names: [Substring: Character] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "ndash": "–", "mdash": "—", "hellip": "…",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "bull": "•", "euro": "€", "copy": "©", "reg": "®", "trade": "™",
    ]

    private static func decode(_ text: Substring) -> String {
        guard text.contains("&") else { return String(text) }
        var out = "", rest = text
        while let start = rest.firstIndex(of: "&") {
            out += rest[..<start]
            rest = rest[rest.index(after: start)...]
            guard let end = rest.prefix(12).firstIndex(of: ";") else { out += "&"; continue }
            let name = rest[..<end]
            let number = name.hasPrefix("#x") || name.hasPrefix("#X") ? UInt32(name.dropFirst(2), radix: 16) : name.hasPrefix("#") ? UInt32(name.dropFirst()) : nil
            if let letter = names[name] ?? number.flatMap(Unicode.Scalar.init).map(Character.init) {
                out.append(letter)
                rest = rest[rest.index(after: end)...]
            } else {
                out += "&"
            }
        }
        return out + rest
    }
}
