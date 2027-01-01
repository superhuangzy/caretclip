@testable import CaretClipApp
import CaretClipCore
import Foundation
import OSLog
import Testing

@Test func exportedMetadataAdmitsOnlyAppCategoriesAndRedactsPolicyValues() {
    let clock = TestClock()
    let now = clock.now
    var preferences = AppPreferences()
    preferences.privacy.setIgnoredTypes(["example.sensitive.query"])
    var summary = DiagnosticSummary(clock: clock, processStartedAt: now, preferences: preferences,
                                    capture: .active, access: .notGranted)
    summary.appendLog(date: now, subsystem: AppIdentity.current.logSubsystem, category: "privacy", level: .notice)
    summary.appendLog(date: now, subsystem: "other", category: "search", level: .debug)
    summary.appendLog(date: now, subsystem: AppIdentity.current.logSubsystem, category: "/Users/secret", level: .error)
    #expect(summary.entries == ["\(now.ISO8601Format()) privacy notice"])
    #expect(!summary.report.contains("sensitive"))
    #expect(!summary.report.contains("secret"))
    #expect(summary.report.contains("ignoredTypes=1"))
}
