import Foundation

public struct SourceGroup: Sendable, Equatable {
    public let source: ClipSource
    public let count: Int
}

/// Slots share a name index. Selecting any retained name admits the entire identity.
struct SourceTable: Sendable {
    private struct Alias: Sendable {
        let bundleID: String?
        let name: String
        let folded: String
        let full: String
        let initials: [UInt8]
        var count = 0
        var latest = (activity: -Double.infinity, rowID: Int64.min)

        init(bundleID: String?, name: String) {
            self.bundleID = bundleID
            self.name = name
            folded = name.folding(options: .caseInsensitive, locale: nil)
            let pinyin = Pinyin.index(name)
            full = pinyin.full
            initials = Array(pinyin.initials.utf8)
        }

        mutating func record(rowID: Int64, activity: Double) {
            if latest.rowID == rowID || latest < (activity, rowID) {
                latest = (activity, rowID)
            }
        }

        func matches(_ term: SearchQuery.Term) -> Bool {
            if folded.contains(term.folded) { return true }
            guard !term.pinyin.isEmpty, !full.isEmpty else { return false }
            if full.contains(String(decoding: term.pinyin, as: UTF8.self)) { return true }
            return initials.withUnsafeBufferPointer { buffer in
                let end = buffer.firstIndex(of: UInt8(ascii: "|")) ?? buffer.endIndex
                let alternate = end < buffer.endIndex ? buffer[(end + 1)...] : nil
                return term.position(in: buffer[..<end], phonetic: true, alternate: alternate) != nil
            }
        }
    }

    private var identities: [String?: [String: Int]] = [:]
    private var aliases: [Alias?] = []
    private var free: [Int] = []
    /// Keep the compact slot even for an unbounded archive with over 65,535 distinct names.
    private var overflow: [Int64: Int] = [:]

    mutating func insert(bundleID: String?, name: String, rowID: Int64, activity: Double) -> UInt16 {
        let index: Int
        if let existing = identities[bundleID]?[name] {
            index = existing
        } else {
            index = free.popLast() ?? aliases.count
            identities[bundleID, default: [:]][name] = index
            if index == aliases.count { aliases.append(nil) }
            aliases[index] = Alias(bundleID: bundleID, name: name)
        }
        aliases[index]?.count += 1
        aliases[index]?.record(rowID: rowID, activity: activity)
        if index < UInt16.max { return UInt16(index) }
        overflow[rowID] = index
        return .max
    }

    private func index(_ compact: UInt16, rowID: Int64) -> Int? {
        compact == .max ? overflow[rowID] : Int(compact)
    }

    func contains(_ compact: UInt16, rowID: Int64, in matches: [Bool]?) -> Bool {
        guard let matches else { return true }
        guard let index = index(compact, rowID: rowID) else { return false }
        return matches[index]
    }

    mutating func record(_ compact: UInt16, rowID: Int64, activity: Double) {
        guard let index = index(compact, rowID: rowID) else { return }
        aliases[index]?.record(rowID: rowID, activity: activity)
    }

    enum Removal { case complete, needsActivityRefresh }

    /// Only deleting the newest reference of a surviving name needs a scan for its predecessor.
    mutating func remove(_ compact: UInt16, rowID: Int64) -> Removal {
        guard let index = index(compact, rowID: rowID) else { return .complete }
        if compact == .max { overflow[rowID] = nil }
        aliases[index]?.count -= 1
        guard let alias = aliases[index] else { return .complete }
        if alias.count == 0 {
            identities[alias.bundleID]?[alias.name] = nil
            if identities[alias.bundleID]?.isEmpty == true { identities[alias.bundleID] = nil }
            aliases[index] = nil
            free.append(index)
            return .complete
        }
        guard alias.latest.rowID == rowID else { return .complete }
        aliases[index]?.latest = (-.infinity, .min)
        return .needsActivityRefresh
    }

    var groups: [SourceGroup] {
        identities.compactMap { id, names -> (group: SourceGroup, latest: (Double, Int64))? in
            let retained = names.values.compactMap { aliases[$0] }
            guard let newest = retained.max(by: { $0.latest < $1.latest }) else { return nil }
            let source = id.map { ClipSource.application(bundleID: $0, displayName: newest.name) } ?? .unknown
            return (SourceGroup(source: source, count: retained.reduce(0) { $0 + $1.count }), newest.latest)
        }.sorted {
            if $0.group.source == .unknown { return false }
            return $1.group.source == .unknown || $0.latest > $1.latest
        }.map(\.group)
    }

    func matching(_ query: SearchQuery) -> [Bool]? {
        guard query.hasSourceFilter else { return nil }
        let term = query.sourceValue.map(SearchQuery.Term.init)
        var matches = Array(repeating: false, count: aliases.count)
        guard let term, term.folded != "unknown", term.folded != "未知" else {
            if let names = identities[query.selectedSource?.bundleID] {
                for index in names.values { matches[index] = true }
            }
            return matches
        }
        for (id, names) in identities {
            guard let id, id.folding(options: .caseInsensitive, locale: nil).contains(term.folded)
                || names.values.contains(where: { aliases[$0]?.matches(term) == true }) else { continue }
            for index in names.values { matches[index] = true }
        }
        return matches
    }
}
