import Foundation

typealias SearchField = Slice<UnsafeBufferPointer<UInt8>>

extension SearchField {
    func reading(at index: Int, alternate: SearchField?) -> UInt8? {
        guard let alternate else { return nil }
        return alternate[alternate.startIndex + (index - startIndex)]
    }
}

extension String {
    /// Keep ASCII case in the hot fields for camelCase boundary scoring.
    var foldedSearchField: String {
        guard unicodeScalars.contains(where: { $0.value > 127 && $0.properties.changesWhenCaseFolded }) else { return self }
        return folding(options: .caseInsensitive, locale: nil)
    }
}

extension Data {
    var searchProjection: Data {
        let text = String(decoding: self, as: UTF8.self)
        let folded = text.utf8.count == text.utf16.count ? text.lowercased() : text.folding(options: .caseInsensitive, locale: nil)
        var bytes = Data(folded.utf8)
        // Match FTS5's external content past embedded NULs, without altering the original.
        let hasNUL = bytes.withUnsafeBytes { buffer in
            guard let start = buffer.baseAddress else { return false }
            return memchr(start, 0, buffer.count) != nil
        }
        if hasNUL {
            bytes.withUnsafeMutableBytes { buffer in
                for index in buffer.indices where buffer[index] == 0 { buffer[index] = 32 }
            }
        }
        return bytes
    }
}

extension UInt8 {
    var lowercaseASCII: UInt8 { (65 ... 90).contains(self) ? self + 32 : self }
}

public struct SearchQuery: Sendable {
    public private(set) var raw: String
    public let freeText: String
    public private(set) var sourceValue: String?
    public private(set) var selectedSource: ClipSource?
    public var hasFreeTerms: Bool { !terms.isEmpty }
    public var hasSourceFilter: Bool { selectedSource != nil || sourceValue != nil }

    public func selects(_ source: ClipSource) -> Bool {
        selectedSource.map { $0.bundleID == source.bundleID } ?? false
    }

    mutating func select(_ source: ClipSource?) {
        raw = freeText
        sourceValue = nil
        selectedSource = source
    }

    let terms: [Term]
    let mask: UInt64
    private static var sourcePattern: Regex<(Substring, Substring?, Substring?)> {
        /(?:^|\s)(?i:app:)(?:"([^"]*)"?|(\S*))/
    }

    public init(_ input: String, source: ClipSource? = nil) {
        raw = input
        var typed: Substring?
        let stripped = input.contains(":") ? input.replacing(Self.sourcePattern) { match in
            typed = match.1 ?? match.2
            return " "
        } : input
        let words = stripped.split(whereSeparator: \.isWhitespace)
        freeText = typed == nil ? input : words.joined(separator: " ")
        sourceValue = typed.flatMap { $0.isEmpty ? nil : String($0) }
        selectedSource = sourceValue == nil ? source : nil
        terms = words.map { Term(String($0)) }
        mask = terms.reduce(0) { $0 | (Self.mask($1.text) & Self.mask($1.pinyin)) }
    }

    /// Map both UTF-16 endpoints through removal of app: fragments and intervening whitespace.
    public func selectionInFreeText(_ selection: NSRange) -> NSRange {
        guard raw != freeText else { return selection }
        let words = raw.split(separator: Self.sourcePattern).flatMap { $0.split(whereSeparator: \.isWhitespace) }
        func position(_ offset: Int) -> Int {
            var start = 0
            for word in words {
                let range = NSRange(word.startIndex ..< word.endIndex, in: raw)
                if offset <= NSMaxRange(range) { return start + max(0, offset - range.location) }
                start += range.length + 1
            }
            return freeText.utf16.count
        }
        let start = position(selection.location)
        return NSRange(location: start, length: position(NSMaxRange(selection)) - start)
    }

    /// A different term may match a hot field such as pinyin or source, so SQL only narrows candidates.
    var trigramPattern: String? {
        func quoted(_ scalars: String.UnicodeScalarView.SubSequence) -> String {
            "\"" + String(scalars).replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let literals = terms.compactMap { term -> String? in
            guard term.indexable else { return nil }
            let scalars = term.folded.unicodeScalars
            // Intersect two postings instead of asking FTS to align every overlapping trigram in a long phrase.
            if scalars.count > 5 { return "(" + quoted(scalars.prefix(3)) + " AND " + quoted(scalars.suffix(3)) + ")" }
            return quoted(scalars[...])
        }
        return literals.isEmpty ? nil : literals.joined(separator: " OR ")
    }

    package struct Term: Sendable, Hashable {
        let folded: String
        let indexable: Bool
        let text: [UInt8]
        let pinyin: [UInt8]

        init(_ input: String) {
            folded = input.folding(options: .caseInsensitive, locale: nil)
            indexable = input.count >= 3 && !input.utf8.contains(0)
            text = Array(folded.utf8)
            pinyin = text.allSatisfy { $0 < 128 } ? text : Array(Pinyin.fold(input).utf8)
        }

        func deepMatch(in body: Data, path: Bool) -> SearchScore? {
            guard let match = body.range(of: Data(text)) else { return nil }
            return SearchScore(path ? .path : .exact, tier: path ? 1 : 6,
                               position: match.lowerBound, length: body.count, size: text.count)
        }

        @inline(__always)
        func position(in field: SearchField, phonetic: Bool = false, alternate: SearchField? = nil) -> Int? {
            let pattern = phonetic ? pinyin : text
            guard !pattern.isEmpty, pattern.count <= field.count else { return nil }
            func matches(_ index: Int, _ byte: UInt8) -> Bool {
                field[index].lowercaseASCII == byte || field.reading(at: index, alternate: alternate) == byte
            }
            for start in field.startIndex ... field.endIndex - pattern.count where matches(start, pattern[0]) {
                var matched = 1
                while matched < pattern.count, matches(start + matched, pattern[matched]) {
                    matched += 1
                }
                if matched == pattern.count { return start - field.startIndex }
            }
            return nil
        }
    }

    static func mask(_ bytes: some Collection<UInt8>) -> UInt64 {
        var bits: UInt64 = 0
        var hash: UInt32 = 0
        for byte in bytes {
            if byte & 0xC0 != 0x80 {
                if hash != 0 { bits |= 1 << (36 + hash % 28) }
                hash = 0
            }
            switch byte.lowercaseASCII {
            case 97 ... 122: bits |= 1 << (byte.lowercaseASCII - 97)
            case 48 ... 57: bits |= 1 << (26 + byte - 48)
            case 128 ... 255:
                if byte >= 0xC0 { hash = 2_166_136_261 }
                hash = (hash ^ UInt32(byte)) &* 16_777_619
            default: break
            }
        }
        if hash != 0 { bits |= 1 << (36 + hash % 28) }
        return bits
    }
}
