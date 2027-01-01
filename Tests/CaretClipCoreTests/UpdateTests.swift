import CaretClipCore
import Foundation
import Testing

@MainActor
private final class ReleaseHTTPClient: HTTPClient {
    var requests: [URLRequest] = []
    var status = 200
    var tag = "v1.10.0"
    var host = "https://github.com"
    var customBody: String?
    var onRequest: (() async -> Void)?

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        await onRequest?()
        if status == 0 { throw URLError(.notConnectedToInternet) }
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                                    headerFields: status == 304 ? nil : ["ETag": "\"release\""]))
        let body = """
        {
          "tag_name":"\(tag)", "body":"Notes",
          "html_url":"\(host)/superhuangzy/caretclip/releases/tag/\(tag)",
          "assets":[
            {"name":"Sources.zip", "browser_download_url":"https://github.com/superhuangzy/caretclip/releases/download/\(tag)/Sources.zip"},
            {"name":"CaretClip.dmg", "browser_download_url":"https://github.com/superhuangzy/caretclip/releases/download/\(tag)/CaretClip.dmg"}
          ]
        }
        """
        return (status == 200 ? Data((customBody ?? body).utf8) : Data(), response)
    }
}

@MainActor
struct UpdateTests {
    private let http = ReleaseHTTPClient()
    let scheduler = FakeEnvironment()
    let clock = FakeClock()

    @Test func parsesLatestReleaseAndReportsAdHocRegrantWithDownloadAndNotes() async {
        let checker: any UpdateCheckingService = GitHubReleaseChecker(http: http, scheduler: scheduler,
                                                                      clock: clock, currentVersion: "1.9.99")
        await checker.check()
        #expect(checker.status == .updateAvailable)
        #expect(http.requests.first?.url?.absoluteString == "https://api.github.com/repos/superhuangzy/caretclip/releases/latest")
        #expect(checker.availableUpdate?.version == "v1.10.0")
        #expect(checker.availableUpdate?.notes == "Notes")
        #expect(checker.availableUpdate?.releaseURL.lastPathComponent == "v1.10.0")
        #expect(checker.availableUpdate?.downloadURL?.lastPathComponent == "CaretClip.dmg")
        #expect(checker.availableUpdate?.requiresAccessibilityRegrant == true)
    }
}

extension UpdateTests {
    @Test func semanticVersionOrdersPreReleasesAndIgnoresBuildMetadata() async {
        for (current, tag, expected) in [
            ("1.0.0", "1.0.1", UpdateCheckStatus.updateAvailable),
            ("1.1.0", "v1.0.95", .upToDate),
            ("1.0.0", "v1.0.0+build.9", .upToDate),
            ("1.0.0-rc.2", "v1.0.0", .updateAvailable),
            ("1.0.0", "v1.0.0-rc.3", .upToDate),
            ("1.0.0-alpha.9", "1.0.0-alpha.11", .updateAvailable),
            ("1.0.0-10", "v1.0.0-alpha", .updateAvailable),
            ("1.0.0-beta", "v1.0.0-beta.1", .updateAvailable),
            ("1.0.0-beta.1", "v1.0.0-ALPHA", .upToDate),
            ("1.0.0", "v01.1.0", .unavailable),
            ("1.0.0", "v1.1.0-01", .unavailable),
            ("1.0.0", "v1.1.0+", .unavailable),
            ("1.0.0", "broken", .unavailable),
        ] {
            http.tag = tag
            let checker = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock, currentVersion: current)
            await checker.check()
            #expect(checker.status == expected, "\(tag) vs \(current)")
            #expect((checker.availableUpdate != nil) == (expected == .updateAvailable))
        }
    }
}

extension UpdateTests {
    @Test func validatedChecksPersistTheirCacheWithoutAnApplicationObserver() async {
        var persisted: [ReleaseCache] = []
        let checker: any UpdateCheckingService = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock) {
            persisted.append($0)
        }
        await checker.check()
        #expect(persisted.map(\.checkedAt) == [clock.now])
        clock.now.addTimeInterval(86400)
        http.status = 304
        await checker.check()
        #expect(persisted.count == 2)
        #expect(persisted.last?.checkedAt == clock.now)
        http.status = 503
        await checker.check()
        #expect(persisted.count == 2)
    }

    @Test func conditionalChecksPersistReleaseAndReevaluateOnUpgrade() async throws {
        let checker = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock)
        await checker.check()
        #expect(http.requests.first?.value(forHTTPHeaderField: "If-None-Match") == nil)
        let first = checker.availableUpdate
        let encoded = try JSONEncoder().encode(checker.cache)
        let cache = try JSONDecoder().decode(ReleaseCache.self, from: encoded)
        let restarted = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock, cache: cache)
        http.status = 304
        clock.now.addTimeInterval(86400)
        await restarted.check()
        #expect(http.requests.last?.value(forHTTPHeaderField: "If-None-Match") == "\"release\"")
        #expect(restarted.status == .updateAvailable)
        #expect(restarted.availableUpdate == first)
        #expect(restarted.cache.checkedAt == clock.now)
        let upgraded = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock, currentVersion: "1.10.0", cache: cache)
        await upgraded.check()
        #expect(upgraded.status == .upToDate)
        #expect(upgraded.availableUpdate == nil)
        let empty = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock)
        await empty.check()
        #expect(empty.status == .unavailable)
    }
}

extension UpdateTests {
    @Test func delayedStartRespectsDayAcrossRestartsAndManualChecksResetTimer() async {
        let checker = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock)
        let service: any UpdateCheckingService = checker
        service.start()
        #expect(scheduler.delay == 30)
        #expect(http.requests.isEmpty)
        clock.now.addTimeInterval(30)
        await scheduler.timer?()
        #expect(scheduler.delay == 86400)
        #expect(http.requests.count == 1)
        service.stop()
        #expect(scheduler.timer == nil)
        clock.now.addTimeInterval(3600)
        let resumed = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock, cache: checker.cache)
        resumed.start()
        #expect(scheduler.delay == 82800)
        let obsolete = scheduler.timer
        await resumed.check()
        #expect(scheduler.delay == 86400)
        await obsolete?()
        let stopped = scheduler.timer
        resumed.stop()
        await stopped?()
        #expect(http.requests.count == 2)
        #expect(scheduler.timer == nil)
        clock.now.addTimeInterval(86500)
        resumed.start()
        #expect(scheduler.delay == 30)
    }
}

extension UpdateTests {
    @Test func offlineServerAndInvalidReleaseKeepCachedNoticeAndRecover() async {
        let checker = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock)
        checker.start()
        await checker.check()
        let cached = checker.cache
        let known = checker.availableUpdate
        clock.now.addTimeInterval(86400)
        for status in [0, 503, 200] {
            http.status = status
            http.host = "file://"
            await checker.check()
            #expect(checker.status == .unavailable)
            #expect(checker.availableUpdate == known)
            #expect(checker.cache == cached)
            #expect(scheduler.delay == 86400)
        }
        http.host = "https://github.com"
        http.tag = "v1.2.1"
        await checker.check()
        #expect(checker.availableUpdate?.version == "v1.2.1")
        #expect(checker.status == .updateAvailable)
    }
}

extension UpdateTests {
    @Test func overlappingChecksShareOneRequestAndMissingDMGStillShowsReleaseNotesLink() async {
        let checker = GitHubReleaseChecker(http: http, scheduler: scheduler, clock: clock)
        http.customBody = """
        {"tag_name":"v2.0.0-beta-test","html_url":"https://github.com/superhuangzy/caretclip/releases/tag/v2.0.0-beta-test","assets":[]}
        """
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, gate) = AsyncStream<Void>.makeStream()
        http.onRequest = {
            signal.finish()
            for await _ in release {}
        }
        checker.start()
        checker.start()
        let first = Task { await checker.check() }
        for await _ in started {}
        await checker.check()
        #expect(http.requests.count == 1)
        gate.finish()
        await first.value
        #expect(checker.availableUpdate?.notes == "")
        #expect(checker.availableUpdate?.downloadURL == nil)
        #expect(checker.availableUpdate?.releaseURL.lastPathComponent == "v2.0.0-beta-test")
    }
}
