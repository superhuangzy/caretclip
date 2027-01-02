/// One fzf-style local alignment workspace per scan. Gaps are allowed in the field only.
struct FuzzyMatcher {
    private struct Column {
        var position = -1
        var score = 0
        var best = Int.min
    }

    private var columns: [Column] = []

    mutating func score(_ pattern: [UInt8], in field: SearchField, alternate: SearchField? = nil) -> Int? {
        align(pattern, in: field, alternate: alternate) { _ in }
    }

    mutating func positions(_ pattern: [UInt8], in field: SearchField, alternate: SearchField? = nil) -> [Int]? {
        guard pattern.count <= field.count else { return nil }
        var latest = Array(repeating: -1, count: pattern.count)
        var best = latest
        var path: [(position: Int, previous: Int)] = []
        var end = -1
        _ = align(pattern, in: field, alternate: alternate) { step in
            let column = step.column
            let previous = column == 0 ? -1 : (step.adjacent ? latest[column - 1] : best[column - 1])
            latest[column] = path.count
            if step.improved { best[column] = path.count }
            if step.winner { end = path.count }
            path.append((step.position - field.startIndex, previous))
        }
        guard end >= 0 else { return nil }
        var result: [Int] = []
        while end >= 0 {
            result.append(path[end].position)
            end = path[end].previous
        }
        return result.reversed()
    }

    private typealias Step = (position: Int, column: Int, adjacent: Bool, improved: Bool, winner: Bool)

    /// Specialize out the trace entirely when ranking the arena.
    @inline(__always)
    private mutating func align(_ pattern: [UInt8], in field: SearchField, alternate: SearchField?, record: (Step) -> Void) -> Int? {
        guard pattern.count > 1, field.count >= pattern.count else { return nil }
        var length = 0
        var start = field.startIndex
        for index in field.indices where field[index].lowercaseASCII == pattern[length] || field.reading(at: index, alternate: alternate) == pattern[length] {
            if length == 0 { start = index }
            length += 1
            if length == pattern.count { break }
        }
        guard length == pattern.count else { return nil }

        if columns.count < length { columns = Array(repeating: Column(), count: length) }
        var mask: UInt64 = 0
        for column in 0 ..< length {
            columns[column] = Column()
            mask |= 1 << (pattern[column] & 63)
        }

        var best: Int?
        for index in start ..< field.endIndex {
            let byte = field[index].lowercaseASCII
            let other = field.reading(at: index, alternate: alternate) ?? byte
            guard mask & ((1 << (byte & 63)) | (1 << (other & 63))) != 0 else { continue }
            let boundary = bonus(in: field, at: index)
            let last = min(length - 1, index - start)
            for column in stride(from: last, through: 0, by: -1) where pattern[column] == byte || pattern[column] == other {
                var score = 16 + 2 * boundary
                var adjacent = false
                if column > 0 {
                    let previous = columns[column - 1]
                    guard previous.position >= 0 else { continue }
                    adjacent = previous.position == index - 1
                    if byte & 0xC0 == 0x80 {
                        // Never assemble a Unicode scalar from nonadjacent bytes.
                        guard adjacent else { continue }
                        score = previous.score
                    } else {
                        // best = max(score + position), so a gap costs 3 then 1 per extra byte.
                        score = previous.best - index - 1 + boundary + 16
                        if adjacent {
                            let contiguous = previous.score + max(4, boundary) + 16
                            adjacent = contiguous >= score
                            score = max(score, contiguous)
                        }
                    }
                }
                record((index, column, adjacent, score + index > columns[column].best,
                        column == length - 1 && score > (best ?? Int.min)))
                columns[column].position = index
                columns[column].score = score
                columns[column].best = max(columns[column].best, score + index)
                if column == length - 1 { best = max(best ?? 0, score) }
            }
        }
        return best
    }

    private func bonus(in field: SearchField, at index: Int) -> Int {
        guard index > field.startIndex else { return 10 }
        let previous = field[index - 1]
        switch previous {
        case 9 ... 13, 32: return 10
        case 47, 44, 58, 59, 124, 45, 95, 46: return 9
        case 48 ... 57, 65 ... 90, 97 ... 122, 128 ... 255:
            let current = field[index]
            if (97 ... 122).contains(previous), (65 ... 90).contains(current) { return 7 }
            if !(48 ... 57).contains(previous), (48 ... 57).contains(current) { return 7 }
            return 0
        default: return 8
        }
    }
}
