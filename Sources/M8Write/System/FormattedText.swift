import AppKit
import M8WriteCore

/// What an app put on the clipboard for its selection.
struct Copied {
    var text: String
    var rtf: Data?
    var html: String?
    /// Password managers mark what they copy. See nspasteboard.org.
    var isSecret = false
    /// The state of the clipboard that this came from.
    var changeCount = 0
}

/// A corrected text that looks like the original, in the format in which the app itself copied it.
struct FormattedText {
    var data: Data
    var type: NSPasteboard.PasteboardType

    /// `nil` when there is nothing to carry over, or no safe way to do it. Then the text goes in plain.
    init?(_ text: String, over original: String, copied: Copied) {
        // Native apps write RTF with their own fonts and sizes. The HTML of web apps gets only the styles, and the rest comes from the page.
        if let rtf = copied.rtf {
            guard let data = Self.rtf(text, over: original, from: rtf) else { return nil }
            (self.data, type) = (data, .rtf)
        } else if let html = copied.html {
            guard let out = StyledHTML(html)?.html(text, over: original) else { return nil }
            (data, type) = (Data(out.utf8), .html)
        } else {
            return nil
        }
    }

    private static func rtf(_ text: String, over original: String, from data: Data) -> Data? {
        guard let source = NSAttributedString(rtf: data, documentAttributes: nil), source.string == original, !source.containsAttachments else { return nil }
        // Lists and tables need more than the look of their letters.
        var hasStructure = false
        source.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: source.length)) { value, _, stop in
            guard let style = value as? NSParagraphStyle, !style.textLists.isEmpty || !style.textBlocks.isEmpty else { return }
            hasStructure = true
            stop.pointee = true
        }
        guard !hasStructure else { return nil }

        // One look for each run, and for every letter the run it is in.
        var looks: [[NSAttributedString.Key: Any]] = [], runs: [Int] = [], styles: [TextStyle] = []
        var location = 0, run = NSRange()
        // Equal texts can still store an "é" differently, and the offsets belong to the RTF.
        for letter in source.string {
            if location >= NSMaxRange(run) {
                looks.append(source.attributes(at: location, effectiveRange: &run))
                styles.append(TextStyle(looks[looks.count - 1]))
            }
            runs.append(looks.count - 1)
            location += letter.utf16.count
        }
        guard styles.contains(where: { $0.weight > 0 }),
              let map = StyleMap.sources(from: original, to: text, isUniform: looks.count == 1, weight: { styles[runs[$0]].weight })
        else { return nil }

        let out = NSMutableAttributedString()
        var letters = "", last = map.first.map { runs[$0] } ?? 0
        for (letter, index) in zip(text, map) {
            if runs[index] != last {
                out.append(NSAttributedString(string: letters, attributes: looks[last]))
                (letters, last) = ("", runs[index])
            }
            letters.append(letter)
        }
        out.append(NSAttributedString(string: letters, attributes: looks[last]))
        return out.rtf(from: NSRange(location: 0, length: out.length))
    }
}

extension TextStyle {
    fileprivate init(_ attributes: [NSAttributedString.Key: Any]) {
        let traits = (attributes[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
        let link = attributes[.link].map { ($0 as? URL)?.absoluteString ?? "\($0)" }
        self.init(
            isBold: traits.contains(.bold), isItalic: traits.contains(.italic),
            isUnderlined: link == nil && (attributes[.underlineStyle] as? Int ?? 0) != 0,
            isStruck: (attributes[.strikethroughStyle] as? Int ?? 0) != 0, link: link)
    }
}
