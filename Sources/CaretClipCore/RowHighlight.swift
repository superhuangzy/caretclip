import Foundation

/// Owned by one Quick Panel session. Only final row text and its display ranges are retained.
public struct RowHighlightCache: Sendable {
    public struct Key: Hashable, Sendable {
        public let id: UUID
        let terms: [SearchQuery.Term]
        public let channel: ClipMatch.Channel?
        public let sourceFiltered: Bool

        public init(id: UUID, query: SearchQuery, channel: ClipMatch.Channel?) {
            self.id = id
            terms = query.highlightTerms
            self.channel = channel
            sourceFiltered = query.hasSourceFilter
        }

        public init(id: UUID, freeText: String, channel: ClipMatch.Channel?, sourceFiltered: Bool = false) {
            self.id = id
            terms = SearchQuery.highlightTerms(in: freeText)
            self.channel = channel
            self.sourceFiltered = sourceFiltered
        }
    }

    private var recent: [(key: Key, row: RowHighlight)] = []

    public init() {}

    public subscript(key: Key) -> RowHighlight? {
        mutating get {
            guard let index = recent.lastIndex(where: { $0.key == key }) else { return nil }
            let entry = recent.remove(at: index)
            recent.append(entry)
            return entry.row
        }
        set {
            recent.removeAll { $0.key == key }
            guard let newValue else { return }
            if recent.count == 128 { recent.removeFirst() }
            recent.append((key, newValue))
        }
    }

    public mutating func remove(_ id: UUID) {
        recent.removeAll { $0.key.id == id }
    }

    public mutating func removeAll() {
        recent.removeAll()
    }
}

public struct RowHighlight: Sendable, Equatable {
    public let text: String
    public let ranges: [NSRange]
    public let sourceRanges: [NSRange]
    public let badge: ClipMatch.Channel?
    public let needsPlainText: Bool
    public let hasLeadingEllipsis: Bool

    package static func title(for clip: Clip) -> String {
        if let metadata = clip.imageMetadata {
            "\(metadata.uti.split(separator: ".").last?.uppercased() ?? "")  \(metadata.width) × \(metadata.height)"
        } else {
            Self.singleLine(clip.previewTitle)
        }
    }

    public init(_ clip: Clip, freeText: String, channel: ClipMatch.Channel?, sourceFiltered: Bool = false, plainText: String? = nil) {
        let key = RowHighlightCache.Key(id: clip.id, freeText: freeText, channel: channel, sourceFiltered: sourceFiltered)
        self.init(clip, key: key, plainText: plainText)
    }

    public init(_ clip: Clip, key: RowHighlightCache.Key, plainText: String? = nil) {
        let interval = ClipInterval.highlightAndPreview.begin()
        defer { interval.end() }
        var title = Self.title(for: clip)
        let terms = key.terms
        let channel = key.channel
        let source: [[NSRange]] = if case let .application(_, name) = clip.source, !key.sourceFiltered {
            Self.aligned(in: name.clipDisplayText, terms: terms)
        } else {
            Array(repeating: [], count: terms.count)
        }
        sourceRanges = source.flatMap(\.self).mergedRanges
        let displayTerms = clip.imageMetadata.map { image in
            terms.map { term in
                if term.folded == image.uti.lowercased(), let format = image.uti.split(separator: ".").last {
                    return SearchQuery.Term(String(format))
                }
                guard term.folded.contains("×"), term.folded != "×" else { return term }
                return SearchQuery.Term(term.folded.replacingOccurrences(of: "×", with: " × "))
            }
        } ?? terms
        var body = Self.aligned(in: title, terms: displayTerms, fallback: channel != .exact)
        let missing = terms.indices.filter { body[$0].isEmpty && (channel != .source || source[$0].isEmpty) }
        let loadable = (clip.kind == .plainText || clip.kind == .richText) && !missing.isEmpty
        needsPlainText = loadable && plainText == nil
        var omitted = false
        if clip.kind == .fileList, channel == .path, !terms.isEmpty {
            let sought = missing.isEmpty ? terms : missing.map { terms[$0] }
            for file in clip.fileSnapshots {
                guard let excerpt = Self.excerpt(file.path, matching: sought) ?? Self.excerpt(file.displayName, matching: sought) else { continue }
                (title, omitted) = excerpt
                body = Self.aligned(in: title, terms: terms)
                break
            }
        } else if !missing.isEmpty, clip.kind == .fileList || (loadable && plainText != nil) {
            let payload = clip.kind == .fileList ? ClipPayload.fileList(clip.fileSnapshots) : .plainText(plainText ?? "")
            let prefix = Self.singleLine(payload.searchPrefix.clipDisplayText)
            let matches = Self.aligned(in: prefix, terms: terms, fallback: channel != .exact)
            if let plainText, missing.contains(where: { matches[$0].isEmpty }),
               let excerpt = Self.excerpt(plainText, matching: missing.map { terms[$0] })
            {
                (title, omitted) = excerpt
                body = Self.aligned(in: title, terms: terms)
            } else if missing.contains(where: { !matches[$0].isEmpty }) {
                title = prefix
                body = matches
            }
        }
        let start = Self.windowStart(in: title, body: body)
        hasLeadingEllipsis = omitted || start > title.startIndex
        text = hasLeadingEllipsis ? "…" + title[start...] : title
        let offset = start.utf16Offset(in: title)
        let shift = hasLeadingEllipsis ? 1 : 0
        ranges = body.flatMap(\.self).compactMap { range -> NSRange? in
            guard NSMaxRange(range) > offset else { return nil }
            let lower = max(offset, range.location)
            return NSRange(location: lower - offset + shift, length: NSMaxRange(range) - lower)
        }.mergedRanges
        badge = channel == .path || needsPlainText || (ranges.isEmpty && sourceRanges.isEmpty) ? channel : nil
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    private static func excerpt(_ text: String, matching terms: [SearchQuery.Term]) -> (String, Bool)? {
        let display = DisplayText(text)
        let first = terms.compactMap { term -> NSRange? in
            var matches = display.exact(term)
            return matches.next(mergeOverlaps: false)
        }.min { $0.location < $1.location }
        guard let first, let range = Range(first, in: text) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -256, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 256, limitedBy: text.endIndex) ?? text.endIndex
        return (singleLine(String(text[start ..< end]).clipDisplayText), start != text.startIndex)
    }

    private static func windowStart(in text: String, body: [[NSRange]]) -> String.Index {
        var hits = body.enumerated().flatMap { term, ranges in
            ranges.map { (term: term, offset: $0.location, units: 0) }
        }.sorted { $0.offset < $1.offset }
        guard let first = hits.first, first.offset > 15 else { return text.startIndex }
        var offset = 0
        var units = 0
        var next = 0
        for character in text {
            while next < hits.count, hits[next].offset <= offset {
                hits[next].units = units
                next += 1
            }
            if next == hits.count { break }
            units += width(character)
            offset += character.utf16.count
        }
        guard hits[0].units > 30 else { return text.startIndex }

        var counts: [Int: Int] = [:]
        var best = 0
        var anchor = 0
        var end = 0
        for hit in hits {
            while end < hits.count, hits[end].units < hit.units + 36 {
                counts[hits[end].term, default: 0] += 1
                end += 1
            }
            if counts.count > best {
                best = counts.count
                anchor = hit.offset
            }
            counts[hit.term, default: 0] -= 1
            if counts[hit.term] == 0 { counts[hit.term] = nil }
        }

        var start = String.Index(utf16Offset: anchor, in: text)
        var preferred = start
        var left = 0
        while start > text.startIndex {
            let previous = text.index(before: start)
            let character = text[previous]
            if left >= 10, character.isWhitespace || character.isPunctuation { return start }
            left += width(character)
            if left > 14 { break }
            start = previous
            if left <= 12 { preferred = start }
        }
        return preferred
    }

    private static func width(_ character: Character) -> Int {
        guard !character.isASCII, let first = character.unicodeScalars.first else { return 1 }
        if first.properties.isIdeographic || first.properties.isEmojiPresentation || character.unicodeScalars.contains("\u{FE0F}") { return 2 }
        switch first.value {
        case 0x1100 ... 0x115F, 0x2E80 ... 0xA4CF, 0xAC00 ... 0xD7A3, 0xFE10 ... 0xFE6F, 0xFF01 ... 0xFF60, 0xFFE0 ... 0xFFE6: return 2
        default: return 1
        }
    }

    public static func sourceRanges(in name: String, query: SearchQuery) -> [NSRange] {
        guard !query.hasSourceFilter else { return [] }
        return aligned(in: name, terms: query.highlightTerms).flatMap(\.self).mergedRanges
    }

    private static func aligned(in text: String, terms: [SearchQuery.Term], fallback: Bool = false) -> [[NSRange]] {
        guard !terms.isEmpty else { return [] }
        let display = DisplayText(text)
        var prefix = PrefixMatches(text: text)
        return terms.map { term in
            let exact = Array(display.exact(term))
            return fallback && exact.isEmpty ? prefix.ranges(for: term) ?? [] : exact
        }
    }
}
