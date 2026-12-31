import Foundation
import Observation

public enum UpdateCheckStatus: Sendable {
    case idle, checking, upToDate, updateAvailable, unavailable
}

public struct AvailableUpdate: Sendable, Codable, Equatable {
    public let version: String
    public let notes: String
    public let releaseURL: URL
    public let downloadURL: URL?
    public let requiresAccessibilityRegrant: Bool
}

public struct ReleaseCache: Sendable, Codable, Equatable {
    public fileprivate(set) var checkedAt: Date?
    fileprivate var etag: String?
    fileprivate var release: AvailableUpdate?

    public init() {}
}

@MainActor
public protocol UpdateCheckingService: Sendable {
    var status: UpdateCheckStatus { get }
    var availableUpdate: AvailableUpdate? { get }
    func start()
    func stop()
    func check() async
}

@MainActor @Observable
public final class GitHubReleaseChecker: UpdateCheckingService {
    public private(set) var status = UpdateCheckStatus.idle
    public private(set) var availableUpdate: AvailableUpdate?
    public private(set) var cache: ReleaseCache
    private let http: any HTTPClient
    private let scheduler: any Scheduler
    private let clock: any Clock
    private let currentVersion: String
    private let saveCache: @MainActor (ReleaseCache) -> Void
    private var cancelTimer: Cancellation?
    private var generation = 0
    private static let daily: TimeInterval = 86400
    private static let endpoint = URL(string: "https://api.github.com/repos/superhuangzy/caretclip/releases/latest")!

    public init(http: any HTTPClient, scheduler: any Scheduler, clock: any Clock,
                currentVersion: String = AppIdentity.marketingVersion, cache: ReleaseCache = ReleaseCache(),
                saveCache: @escaping @MainActor (ReleaseCache) -> Void = { _ in })
    {
        self.http = http
        self.scheduler = scheduler
        self.clock = clock
        self.currentVersion = currentVersion
        self.cache = cache
        self.saveCache = saveCache
        if let release = cache.release { try? evaluate(release) }
    }

    private func evaluate(_ release: AvailableUpdate) throws {
        let prefix = "https://github.com/superhuangzy/caretclip/releases/"
        guard release.releaseURL.absoluteString.hasPrefix(prefix + "tag/"),
              release.downloadURL.map({ $0.absoluteString.hasPrefix(prefix + "download/") && $0.pathExtension.lowercased() == "dmg" }) ?? true
        else { throw URLError(.badURL) }
        guard let latest = SemanticVersion(release.version), let installed = SemanticVersion(currentVersion) else {
            throw URLError(.cannotParseResponse)
        }
        availableUpdate = latest > installed ? release : nil
        status = availableUpdate == nil ? .upToDate : .updateAvailable
    }

    public func start() {
        guard cancelTimer == nil else { return }
        let elapsed = cache.checkedAt.map { max(0, clock.now.timeIntervalSince($0)) } ?? Self.daily
        schedule(after: max(30, Self.daily - elapsed))
    }

    public func stop() {
        generation += 1
        cancelTimer?()
        cancelTimer = nil
    }

    private func schedule(after delay: TimeInterval) {
        stop()
        cancelTimer = scheduler.schedule(after: delay, repeating: nil, tolerance: 1) { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            await check()
        }
    }

    public func check() async {
        guard status != .checking else { return }
        status = .checking
        defer {
            if cancelTimer != nil { schedule(after: Self.daily) }
        }
        var request = URLRequest(url: Self.endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("CaretClip/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.setValue(cache.etag, forHTTPHeaderField: "If-None-Match")
        do {
            let (data, response) = try await http.data(for: request)
            var updated = cache
            switch response.statusCode {
            case 200:
                updated.release = try JSONDecoder().decode(Release.self, from: data).update
                updated.etag = response.value(forHTTPHeaderField: "ETag")
            case 304:
                updated.etag = response.value(forHTTPHeaderField: "ETag") ?? cache.etag
            default: throw URLError(.badServerResponse)
            }
            guard let release = updated.release else { throw URLError(.badServerResponse) }
            try evaluate(release)
            updated.checkedAt = clock.now
            cache = updated
            saveCache(updated)
        } catch {
            status = .unavailable
        }
    }

    private struct Release: Decodable {
        let tagName: String
        let body: String?
        let htmlURL: URL
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", body, htmlURL = "html_url", assets
        }

        struct Asset: Decodable {
            let name: String
            let url: URL

            enum CodingKeys: String, CodingKey {
                case name, url = "browser_download_url"
            }
        }

        var update: AvailableUpdate {
            let dmg = assets.first { $0.name.lowercased().hasSuffix(".dmg") }
            return AvailableUpdate(version: tagName, notes: body ?? "", releaseURL: htmlURL, downloadURL: dmg?.url,
                                   requiresAccessibilityRegrant: true)
        }
    }
}

private struct SemanticVersion: Comparable {
    let core: [Substring]
    let prerelease: [Substring]

    init?(_ tag: String) {
        let version = tag.dropFirst(tag.hasPrefix("v") ? 1 : 0)
        let build = version.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        let parts = build[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        core = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        prerelease = parts.count > 1 ? parts[1].split(separator: ".", omittingEmptySubsequences: false) : []
        func identifier(_ part: Substring) -> Bool {
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        func number(_ part: Substring) -> Bool {
            !part.isEmpty && (part == "0" || part.first != "0") && part.allSatisfy { $0.isASCII && $0.isNumber }
        }
        guard core.count == 3, core.allSatisfy(number),
              prerelease.allSatisfy({ identifier($0) && (!$0.allSatisfy(\.isNumber) || number($0)) }) else { return nil }
        if build.count == 2, !build[1].split(separator: ".", omittingEmptySubsequences: false).allSatisfy(identifier) {
            return nil
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.core == rhs.core, lhs.prerelease.isEmpty != rhs.prerelease.isEmpty { return !lhs.prerelease.isEmpty }
        for (left, right) in zip(lhs.core + lhs.prerelease, rhs.core + rhs.prerelease) where left != right {
            let numeric = left.allSatisfy(\.isNumber)
            if numeric != right.allSatisfy(\.isNumber) { return numeric }
            if numeric, left.count != right.count { return left.count < right.count }
            return left < right
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}
