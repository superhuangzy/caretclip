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
    private var text = 0
    private var images = 0
    private var files = 0
    private var pinned = 0

    init(filter: ClipFilter, limit: Int) {
        self.filter = filter
        self.limit = limit
    }

    var page: ClipSearchResults {
        ClipSearchResults(hits: heap.sorted(by: >).map(\.hit), counts: [
            .all: text + images + files, .text: text, .images: images, .files: files, .pinned: pinned,
        ])
    }

    mutating func include(_ candidate: RankedClip) {
        let hit = candidate.hit
        switch hit.kind {
        case .plainText, .richText: text += 1
        case .image: images += 1
        case .fileList: files += 1
        }
        if hit.isPinned { pinned += 1 }
        if accepts(hit) { keep(candidate) }
    }

    private func accepts(_ hit: ClipMatch) -> Bool {
        filter == .all || filter == hit.category || (filter == .pinned && hit.isPinned)
    }

    mutating func promote(_ candidate: RankedClip) {
        guard accepts(candidate.hit) else { return }
        if let index = heap.firstIndex(where: { $0.rowID == candidate.rowID }) {
            siftDown(candidate, from: index)
        } else {
            keep(candidate)
        }
    }

    mutating func merge(_ other: Self) {
        text += other.text
        images += other.images
        files += other.files
        pinned += other.pinned
        for candidate in other.heap { keep(candidate) }
    }

    private mutating func keep(_ candidate: RankedClip) {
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
        siftDown(candidate, from: 0)
    }

    private mutating func siftDown(_ candidate: RankedClip, from start: Int) {
        var index = start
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
