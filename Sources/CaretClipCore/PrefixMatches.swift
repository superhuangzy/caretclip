import Foundation

/// Fallback uses exactly the short fields indexed for search, even in a long preview.
struct PrefixMatches {
    let text: String
    private lazy var body = ClipPayload.plainText(text).searchPrefix
    private lazy var field = Array(body.foldedSearchField.utf8)
    private lazy var phonetics = Pinyin.index(String(text.prefix(256)), trackingRanges: true)

    init(text: String) {
        self.text = text
    }

    mutating func ranges(for term: SearchQuery.Term) -> [NSRange]? {
        var fuzzy = FuzzyMatcher()
        guard let positions = field.withUnsafeBufferPointer({ fuzzy.positions(term.text, in: $0[...]) }) else {
            return phonetics.ranges(for: term)
        }
        var bytes = 0
        var offset = 0
        var remaining = positions[...]
        var ranges: [NSRange] = []
        for character in body {
            let length = character.utf16.count
            bytes += character.isASCII ? 1 : String(character).foldedSearchField.utf8.count
            if let next = remaining.first, next < bytes {
                let range = NSRange(location: offset, length: length)
                ranges.append((text as NSString).rangeOfComposedCharacterSequences(for: range))
                remaining = remaining.drop(while: { $0 < bytes })
                if remaining.isEmpty { break }
            }
            offset += length
        }
        return ranges.isEmpty ? nil : ranges.mergedRanges
    }
}

private extension Pinyin.Index {
    func ranges(for term: SearchQuery.Term) -> [NSRange]? {
        func mapped(_ positions: some Collection<Int>, in ranges: [NSRange?]) -> [NSRange]? {
            let fragments = positions.compactMap { ranges[$0] }
            return fragments.count == positions.count ? fragments.mergedRanges : nil
        }
        let count = term.pinyin.count
        if let start = Array(full.utf8).withUnsafeBufferPointer({ term.position(in: $0[...], phonetic: true) }) {
            return mapped(start ..< start + count, in: fullRanges)
        }
        return Array(initials.utf8).withUnsafeBufferPointer { bytes in
            let field = bytes.prefix(initialRanges.count)
            let alternate = bytes.count > field.count ? bytes.suffix(field.count) : nil
            if let start = term.position(in: field, phonetic: true, alternate: alternate) {
                return mapped(start ..< start + count, in: initialRanges)
            }
            var fuzzy = FuzzyMatcher()
            guard let positions = fuzzy.positions(term.pinyin, in: field, alternate: alternate) else { return nil }
            return mapped(positions, in: initialRanges)
        }
    }
}
