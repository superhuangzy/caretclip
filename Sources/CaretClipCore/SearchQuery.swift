import Foundation

typealias SearchField = Slice<UnsafeBufferPointer<UInt8>>

extension UInt8 {
    var lowercaseASCII: UInt8 { (65 ... 90).contains(self) ? self + 32 : self }
}

struct SearchQuery: Sendable {
    let terms: [Term]
    let mask: UInt64

    init(_ input: String) {
        terms = input.split(whereSeparator: \.isWhitespace).map { Term(String($0)) }
        mask = terms.reduce(0) { $0 | (Self.mask($1.text) & Self.mask($1.pinyin)) }
    }

    /// A different term may match a hot field such as pinyin or source, so SQL only narrows candidates.
    var trigramPattern: String? {
        let literals = terms.compactMap { term -> String? in
            guard term.original.count >= 3, !term.original.utf8.contains(0) else { return nil }
            return "\"" + term.original.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return literals.isEmpty ? nil : literals.joined(separator: " OR ")
    }

    struct Term: Sendable {
        let original: String
        let text: [UInt8]
        let pinyin: [UInt8]

        init(_ input: String) {
            original = input
            text = Array(input.lowercased().utf8)
            pinyin = text.allSatisfy { $0 < 128 } ? text : Array(Pinyin.fold(input).utf8)
        }

        func deepMatch(in body: String, path: Bool) -> SearchScore? {
            let position: Int
            if text.allSatisfy({ $0 < 128 }), let offset = body.utf8.withContiguousStorageIfAvailable({ self.position(in: $0[...]) }) ?? nil {
                position = offset
            } else if original.unicodeScalars.contains(where: \.properties.isCased) {
                guard let range = body.range(of: original, options: [.caseInsensitive, .literal]) else { return nil }
                position = body.utf8.distance(from: body.startIndex, to: range.lowerBound)
            } else {
                // Uncased terms need no Unicode case folding across thousands of file paths.
                guard let range = Data(body.utf8).range(of: Data(text)) else { return nil }
                position = range.lowerBound
            }
            return SearchScore(path ? .path : .exact, tier: path ? 1 : 6,
                               position: position, length: body.utf8.count, size: text.count)
        }

        @inline(__always)
        func position(in field: SearchField, phonetic: Bool = false) -> Int? {
            let pattern = phonetic ? pinyin : text
            guard !pattern.isEmpty, pattern.count <= field.count else { return nil }
            for start in field.startIndex ... field.endIndex - pattern.count where field[start].lowercaseASCII == pattern[0] {
                var matched = 1
                while matched < pattern.count, field[start + matched].lowercaseASCII == pattern[matched] {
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
