import Foundation

extension SearchQuery {
    package var highlightTerms: [Term] { Self.distinct(terms) }

    static func highlightTerms(in freeText: String) -> [Term] {
        distinct(freeText.split(whereSeparator: \.isWhitespace).map { Term(String($0)) })
    }

    private static func distinct(_ terms: [Term]) -> [Term] {
        guard terms.count > 1 else { return terms }
        var seen: Set<[UInt8]> = []
        return terms.filter { seen.insert($0.text).inserted }
    }
}

public struct PreviewHighlights: Sendable, Equatable {
    public struct Match: Sendable, Equatable {
        public let ranges: [NSRange]
        public var first: NSRange { ranges[0] }

        fileprivate func overlaps(_ other: Self) -> Bool {
            ranges.contains { fragment in
                other.ranges.contains { NSIntersectionRange(fragment, $0).length > 0 }
            }
        }
    }

    private static let limit = 1000
    private let terms: [SearchQuery.Term]
    public let matches: [Match]
    public var isCapped: Bool { matches.count == Self.limit }
    package private(set) var current: Int?

    package mutating func advance(backward: Bool) {
        guard let current else { return }
        self.current = (current + (backward ? matches.count - 1 : 1)) % matches.count
    }

    package mutating func resume(from previous: Self?) -> Bool {
        guard let previous, previous.terms == terms, let index = previous.current, !matches.isEmpty else { return false }
        current = min(index, matches.count - 1)
        return true
    }

    public init(_ text: String, freeText: String) {
        self.init(text, terms: SearchQuery.highlightTerms(in: freeText))
    }

    package init(_ text: String, terms: [SearchQuery.Term]) {
        self.terms = terms
        let interval = ClipInterval.highlightAndPreview.begin()
        defer { interval.end() }
        guard !terms.isEmpty else {
            matches = []
            return
        }
        let display = DisplayText(text)
        var prefix = PrefixMatches(text: text)
        var streams = terms.map { display.exact($0) }
        var heads = streams.indices.map { index -> Match? in
            if let exact = streams[index].next() { return Match(ranges: [exact]) }
            return prefix.ranges(for: terms[index]).map(Match.init)
        }
        var result: [Match] = []
        var active = 0
        // Keep only one pending occurrence per term, even for single-letter searches in 10 MB.
        while !Task.isCancelled,
              let index = heads.indices.min(by: { (heads[$0]?.first.location ?? NSNotFound) < (heads[$1]?.first.location ?? NSNotFound) }),
              let match = heads[index]
        {
            // Another term can hit a later fragment of a jump, with unrelated hits in the gap.
            while active < result.count, let tail = result[active].ranges.last, NSMaxRange(tail) <= match.first.location { active += 1 }
            var combined = match
            for prior in (active ..< result.count).reversed() where result[prior].overlaps(match) {
                combined = Match(ranges: (result.remove(at: prior).ranges + combined.ranges).mergedRanges)
            }
            guard result.count < Self.limit else { break }
            result.append(combined)
            heads[index] = streams[index].next().map { Match(ranges: [$0]) }
        }
        matches = result.sorted { $0.first.location < $1.first.location }
        current = matches.indices.first
    }
}

extension [NSRange] {
    var mergedRanges: [NSRange] {
        var result: [NSRange] = []
        for range in sorted(by: { $0.location < $1.location }) {
            if let last = result.last, NSMaxRange(last) >= range.location {
                result[result.count - 1] = NSUnionRange(last, range)
            } else {
                result.append(range)
            }
        }
        return result
    }
}

struct DisplayText {
    let text: String
    private let source: NSString
    private let folded: [UInt16]

    init(_ text: String) {
        self.text = text
        source = text as NSString
        folded = Array(text.folding(options: .caseInsensitive, locale: nil).utf16)
    }

    func exact(_ term: SearchQuery.Term) -> ExactMatches {
        ExactMatches(display: self, term: term.folded)
    }

    struct ExactMatches: Sequence, IteratorProtocol {
        let display: DisplayText
        let term: [UInt16]
        let prefix: [Int]
        var index: String.Index
        var cursor = 0
        var matched = 0
        var foldedOffset = 0
        var originalOffset = 0

        init(display: DisplayText, term: String) {
            self.display = display
            index = display.text.startIndex
            self.term = Array(term.utf16)
            // KMP keeps overlapping starts without rescanning long runs of the same character.
            var prefix = Array(repeating: 0, count: self.term.count)
            for offset in self.term.indices.dropFirst() {
                var length = prefix[offset - 1]
                while length > 0, self.term[length] != self.term[offset] { length = prefix[length - 1] }
                if self.term[length] == self.term[offset] { prefix[offset] = length + 1 }
            }
            self.prefix = prefix
        }

        mutating func next() -> NSRange? { next(mergeOverlaps: true) }

        mutating func next(mergeOverlaps: Bool) -> NSRange? {
            guard !term.isEmpty else { return nil }
            var startOffset: Int?
            var endOffset = 0
            while cursor < display.folded.count {
                if cursor.isMultiple(of: 16384), Task.isCancelled { return nil }
                let unit = display.folded[cursor]
                cursor += 1
                while matched > 0, term[matched] != unit { matched = prefix[matched - 1] }
                if term[matched] == unit { matched += 1 }
                if matched == term.count {
                    if startOffset == nil { startOffset = cursor - matched }
                    endOffset = cursor
                    matched = prefix[matched - 1]
                    if !mergeOverlaps { break }
                }
                if startOffset != nil, cursor - matched >= endOffset { break }
            }
            guard let startOffset else { return nil }
            let range = NSRange(startOffset ..< endOffset)
            guard display.source.length != display.folded.count else {
                return display.source.rangeOfComposedCharacterSequences(for: range)
            }
            // Case folding can expand a grapheme (ß → ss). Walk the original only once per term.
            var start = originalOffset
            while index < display.text.endIndex {
                let character = display.text[index]
                let length = character.utf16.count
                let width = character.isASCII ? 1 : String(character).folding(options: .caseInsensitive, locale: nil).utf16.count
                if foldedOffset <= range.location { start = originalOffset }
                if foldedOffset + width >= endOffset {
                    return NSRange(location: start, length: originalOffset + length - start)
                }
                originalOffset += length
                foldedOffset += width
                display.text.formIndex(after: &index)
            }
            return nil
        }
    }
}
