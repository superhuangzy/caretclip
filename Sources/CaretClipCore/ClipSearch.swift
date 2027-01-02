import Foundation
import GRDB

public struct ClipMatch: Identifiable, Equatable, Sendable {
    public enum Channel: Sendable {
        case exact, fuzzy, pinyin, initials, source, path
    }

    public let id: UUID
    public let kind: ClipKind
    public let isPinned: Bool
    public let channel: Channel?

    var category: ClipFilter {
        switch kind {
        case .plainText, .richText: .text
        case .image: .images
        case .fileList: .files
        }
    }
}

public struct ClipSearchResults: Equatable, Sendable {
    public let hits: [ClipMatch]
    public let counts: [ClipFilter: Int]
    var isProvisionalEmpty = false
    var sourceIsEmpty = false

    fileprivate static let emptySource = Self(
        hits: [], counts: Dictionary(uniqueKeysWithValues: ClipFilter.allCases.map { ($0, 0) }), sourceIsEmpty: true
    )

    fileprivate var prefix: Self {
        Self(hits: hits, counts: counts, isProvisionalEmpty: hits.isEmpty, sourceIsEmpty: sourceIsEmpty)
    }
}

public extension ClipStore {
    func warmSearch() async throws {
        guard searchArena == nil else { return }
        if let searchWarmup { return try await searchWarmup.value }
        let task = Task(priority: .utility) {
            while searchArena == nil {
                let revision = searchRevision
                let snapshot = try await database.read { db in try SearchArena(db) }
                try Task.checkCancellation()
                guard revision == searchRevision else { continue }
                searchArena = snapshot
            }
        }
        searchWarmup = task
        defer { searchWarmup = nil }
        try await task.value
    }

    func sourceGroups() async throws -> [SourceGroup] {
        try await warmSearch()
        return searchArena?.sources.groups ?? []
    }

    /// Immediate, bounded fallback for a cold store. Use search for automatic refreshes.
    func searchPrefix(_ query: String, filter: ClipFilter = .all, source: ClipSource? = nil, limit: Int = 100) throws -> ClipSearchResults {
        let interval = ClipInterval.search.begin()
        defer { interval.end() }
        return try searchPrefix(query, filter: filter, source: source, limit: limit, serial: false)
    }

    package func searchPrefix(_ input: String, filter: ClipFilter, source: ClipSource? = nil, limit: Int, serial: Bool) throws -> ClipSearchResults {
        try searchPrefix(SearchQuery(input, source: source), filter: filter, limit: limit, serial: serial)
    }

    private func searchPrefix(_ query: SearchQuery, filter: ClipFilter, limit: Int, serial: Bool) throws -> ClipSearchResults {
        try Task.checkCancellation()
        let arena = try searchArena ?? database.read { db in try SearchArena(db, firstPage: true) }
        let sourceMatches = arena.sources.matching(query)
        if sourceMatches?.contains(true) == false { return .emptySource }
        return arena.search(query, sourceMatches: sourceMatches, filter: filter, limit: max(0, limit),
                            now: clock.now.timeIntervalSinceReferenceDate, serial: serial).page
    }

    nonisolated func search(_ input: String, filter: ClipFilter = .all, source: ClipSource? = nil, limit: Int = 100,
                            live: Bool = false, incremental: Bool = true) -> AsyncThrowingStream<ClipSearchResults, Error>
    {
        search(SearchQuery(input, source: source), filter: filter, limit: limit, live: live, incremental: incremental)
    }

    internal nonisolated func search(_ query: SearchQuery, filter: ClipFilter, limit: Int,
                                     live: Bool, incremental: Bool) -> AsyncThrowingStream<ClipSearchResults, Error>
    {
        AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    try await publish(query, filter: filter, limit: limit, live: live, incremental: incremental, to: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    private func publish(_ input: SearchQuery, filter: ClipFilter, limit: Int, live: Bool, incremental: Bool,
                         to output: AsyncThrowingStream<ClipSearchResults, Error>.Continuation) async throws
    {
        guard live else { return try await searchOnce(input, filter: filter, limit: limit, incremental: incremental, to: output) }
        let id = UUID()
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        searchObservers[id] = signal
        defer { searchObservers[id] = nil }
        try await searchOnce(input, filter: filter, limit: limit, incremental: incremental, to: output)
        for await _ in changes {
            // A partial page can temporarily hide a locked preview selected from the previous deep results.
            try await searchOnce(input, filter: filter, limit: limit, incremental: false, to: output)
        }
    }

    private func searchOnce(_ query: SearchQuery, filter: ClipFilter, limit: Int, incremental: Bool,
                            to continuation: AsyncThrowingStream<ClipSearchResults, Error>.Continuation) async throws
    {
        let interval = ClipInterval.search.begin()
        defer { interval.end() }
        if searchArena == nil {
            if incremental { try continuation.yield(searchPrefix(query, filter: filter, limit: limit, serial: false).prefix) }
            try await warmSearch()
        }
        while let arena = searchArena {
            try Task.checkCancellation()
            let revision = searchRevision
            let now = clock.now.timeIntervalSinceReferenceDate
            let sourceMatches = arena.sources.matching(query)
            if sourceMatches?.contains(true) == false {
                continuation.yield(.emptySource)
                return
            }
            let hot = arena.search(query, sourceMatches: sourceMatches, filter: filter, limit: max(0, limit), now: now)
            let page = hot.page
            guard let pattern = query.trigramPattern else {
                continuation.yield(page)
                return
            }
            if incremental { continuation.yield(page.prefix) }
            let combined = try await database.read { db in
                try arena.supplement(hot, in: db, pattern: pattern, query: query, sourceMatches: sourceMatches, now: now)
            }
            try Task.checkCancellation()
            guard revision == searchRevision else { continue }
            if !incremental || combined != page.prefix { continuation.yield(combined) }
            return
        }
    }

    nonisolated func clips(for matches: [ClipMatch]) async throws -> [Clip] {
        try await database.read { db in
            let lookup = try db.cachedStatement(sql: "SELECT * FROM clips WHERE id = ?")
            return try matches.compactMap { match in
                guard let row = try Row.fetchOne(lookup, arguments: [match.id]) else { return nil }
                return try Clip(row: row, db: db)
            }
        }
    }
}
