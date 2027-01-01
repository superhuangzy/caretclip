struct SearchScore {
    let channel: ClipMatch.Channel
    let tier: Int
    let quality: Int

    init(_ channel: ClipMatch.Channel, tier: Int, quality: Int) {
        self.channel = channel
        self.tier = tier
        self.quality = min(300, quality)
    }

    init(_ channel: ClipMatch.Channel, tier: Int, position: Int, length: Int, size: Int) {
        self.init(channel, tier: tier, quality: max(0, 200 - position) + 100 * size / length)
    }
}

struct RankedClip: Sendable, Comparable {
    let hit: ClipMatch
    let score: Int
    let date: Double
    let rowID: Int64

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.score != rhs.score { return lhs.score < rhs.score }
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        return lhs.rowID < rhs.rowID
    }
}

/// Count every match for the filter bar, retaining just the best visible page in a min-heap.
struct RankedResults: Sendable {
    let filter: ClipFilter
    let limit: Int
    private var heap: [RankedClip] = []
    private var promotions: [Int64: RankedClip] = [:]
    private var text = 0
    private var images = 0
    private var files = 0
    private var pinned = 0

    init(filter: ClipFilter, limit: Int) {
        self.filter = filter
        self.limit = limit
    }

    var page: ClipSearchResults {
        var ranked = heap
        if !promotions.isEmpty {
            ranked.removeAll { promotions[$0.rowID] != nil }
            ranked.append(contentsOf: promotions.values)
        }
        let order = Self.order(ranked)
        return ClipSearchResults(hits: order.prefix(limit).map { ranked[$0].hit }, counts: [
            .all: text + images + files, .text: text, .images: images, .files: files, .pinned: pinned,
        ])
    }

    private static func order(_ items: [RankedClip]) -> [Int] {
        guard items.count >= 512 else { return items.indices.sorted { items[$0] > items[$1] } }
        // Scores are bounded by the ranking tiers. Group indices by score, sorting only out-of-order ties.
        let maximum = items.reduce(0) { max($0, $1.score) }
        var ends = Array(repeating: 0, count: maximum + 1)
        for item in items { ends[item.score] += 1 }
        var offset = 0
        for score in ends.indices.reversed() {
            let count = ends[score]
            ends[score] = offset
            offset += count
        }
        var indices = Array(repeating: 0, count: items.count)
        for index in items.indices {
            let score = items[index].score
            indices[ends[score]] = index
            ends[score] += 1
        }
        var start = 0
        for end in ends.reversed() where end > start {
            for index in (start + 1) ..< end where items[indices[index - 1]] < items[indices[index]] {
                indices[start ..< end].sort { items[$0] > items[$1] }
                break
            }
            start = end
        }
        return indices
    }

    mutating func include(_ candidate: RankedClip) {
        let hit = candidate.hit
        switch hit.category {
        case .text: text += 1
        case .images: images += 1
        case .files: files += 1
        case .all, .pinned: break
        }
        if hit.isPinned { pinned += 1 }
        if accepts(hit) { keep(candidate) }
    }

    private func accepts(_ hit: ClipMatch) -> Bool {
        filter == .all || filter == hit.category || (filter == .pinned && hit.isPinned)
    }

    mutating func promote(_ candidate: RankedClip) {
        // Overlay deep upgrades once, including hot matches originally below the page cutoff.
        guard limit > 0, accepts(candidate.hit) else { return }
        promotions[candidate.rowID] = candidate
    }

    mutating func merge(_ other: Self) {
        text += other.text
        images += other.images
        files += other.files
        pinned += other.pinned
        if limit == .max { heap.append(contentsOf: other.heap) }
        else { for candidate in other.heap { keep(candidate) } }
    }

    private mutating func keep(_ candidate: RankedClip) {
        if limit == .max {
            heap.append(candidate)
            return
        }
        if heap.count < limit {
            var index = heap.count
            heap.append(candidate)
            while index > 0 {
                let parent = (index - 1) / 2
                guard heap[parent] > candidate else { break }
                heap.swapAt(parent, index)
                index = parent
            }
            return
        }
        guard limit > 0, candidate > heap[0] else { return }
        var index = 0
        while 2 * index + 1 < heap.count {
            var child = 2 * index + 1
            if child + 1 < heap.count, heap[child + 1] < heap[child] { child += 1 }
            guard heap[child] < candidate else { break }
            heap[index] = heap[child]
            index = child
        }
        heap[index] = candidate
    }
}
