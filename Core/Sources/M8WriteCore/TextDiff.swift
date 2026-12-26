import Foundation

public struct DiffSegment: Equatable, Sendable {
    public enum Kind: Sendable { case same, removed, added }
    public var kind: Kind
    public var text: String

    public init(_ kind: Kind, _ text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct TextDiff: Equatable, Sendable {
    public let segments: [DiffSegment]
    /// Number of separate edited places.
    public let changeCount: Int
    /// Share of the characters that survived, 0...1.
    public let similarity: Double

    /// Below this the coloured view is more noise than help.
    public var isReadable: Bool { similarity >= 0.6 }

    /// `CollectionDifference` is quadratic in the number of edits.
    private static let tokenLimit = 4000

    public init(from old: String, to new: String) {
        let a = Self.tokens(old), b = Self.tokens(new)
        guard a.count <= Self.tokenLimit, b.count <= Self.tokenLimit else {
            segments = old == new ? [.init(.same, new)] : [.init(.removed, old), .init(.added, new)]
            changeCount = old == new ? 0 : 1
            similarity = old == new ? 1 : 0
            return
        }

        var removed = Set<Int>(), added = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }

        var raw: [DiffSegment] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                raw.append(.init(.removed, a[i])); i += 1
            } else if j < b.count, added.contains(j) {
                raw.append(.init(.added, b[j])); j += 1
            } else {
                raw.append(.init(.same, b[j])); i += 1; j += 1
            }
        }

        segments = Self.group(raw)
        var count = 0
        var inChange = false
        for s in segments {
            if s.kind == .same { inChange = false } else if !inChange { count += 1; inChange = true }
        }
        changeCount = count
        let same = segments.reduce(0) { $0 + ($1.kind == .same ? $1.text.count : 0) }
        similarity = old.isEmpty && new.isEmpty ? 1 : Double(same * 2) / Double(max(1, old.count + new.count))
    }

    /// Joins edits that only a space separates and puts each removal before its replacement.
    private static func group(_ raw: [DiffSegment]) -> [DiffSegment] {
        var out: [DiffSegment] = []
        var removed = "", added = "", gap = ""

        func flush() {
            if !removed.isEmpty { out.append(.init(.removed, removed)) }
            if !added.isEmpty { out.append(.init(.added, added)) }
            removed = ""; added = ""
            if !gap.isEmpty { appendSame(gap); gap = "" }
        }
        func appendSame(_ text: String) {
            if out.last?.kind == .same { out[out.count - 1].text += text } else { out.append(.init(.same, text)) }
        }

        for s in raw {
            switch s.kind {
            case .same:
                let changing = !(removed.isEmpty && added.isEmpty)
                if changing, gap.isEmpty, s.text == " " { gap = s.text } else { flush(); appendSame(s.text) }
            case .removed, .added:
                if !gap.isEmpty { removed += gap; added += gap; gap = "" }
                if s.kind == .removed { removed += s.text } else { added += s.text }
            }
        }
        flush()
        return out
    }

    static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var word = ""
        for c in s {
            if Script.isSpaceless(c) {
                if !word.isEmpty { out.append(word); word = "" }
                out.append(String(c))
            } else if c.isLetter || c.isNumber || ((c == "'" || c == "’") && !word.isEmpty) {
                word.append(c)
            } else {
                if !word.isEmpty { out.append(word); word = "" }
                out.append(String(c))
            }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }
}
