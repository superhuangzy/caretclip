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
    public let matches: [Match]
    public var isCapped: Bool { matches.count == Self.limit }

    public init(_ text: String, freeText: String) {
        self.init(text, terms: SearchQuery.highlightTerms(in: freeText))
    }

    package init(_ text: String, terms: [SearchQuery.Term]) {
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
    private let folded: NSString

    init(_ text: String) {
        self.text = text
        source = text as NSString
        folded = text.folding(options: .caseInsensitive, locale: nil) as NSString
    }

    func exact(_ term: SearchQuery.Term) -> ExactMatches {
        ExactMatches(display: self, term: term.folded, index: text.startIndex)
    }

    struct ExactMatches: Sequence, IteratorProtocol {
        let display: DisplayText
        let term: String
        var index: String.Index
        var searchStart = 0
        var foldedOffset = 0
        var originalOffset = 0

        mutating func next() -> NSRange? {
            let remaining = NSRange(location: searchStart, length: display.folded.length - searchStart)
            let range = display.folded.range(of: term, options: .literal, range: remaining)
            guard range.location != NSNotFound, range.length > 0 else {
                searchStart = display.folded.length
                return nil
            }
            searchStart = NSMaxRange(range)
            guard display.source.length != display.folded.length else {
                return display.source.rangeOfComposedCharacterSequences(for: range)
            }
            // Case folding can expand a grapheme (ß → ss). Walk the original only once per term.
            var start = originalOffset
            while index < display.text.endIndex {
                let character = display.text[index]
                let length = character.utf16.count
                let width = character.isASCII ? 1 : String(character).folding(options: .caseInsensitive, locale: nil).utf16.count
                if foldedOffset <= range.location { start = originalOffset }
                if foldedOffset + width >= searchStart {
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
