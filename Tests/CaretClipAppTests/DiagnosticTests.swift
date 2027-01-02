@testable import CaretClipApp
import CaretClipCore
import Foundation
import OSLog
import Testing

@Test func diagnosticsReportOnlyTheSourceShortcutState() {
    let clock = TestClock()
    var preferences = AppPreferences()
    preferences.privacy.appExclusions = [.init(bundleID: "org.private.app")]
    preferences.privacy.setIgnoredTypes(["private.query"])
    let custom = HotKeyBinding(carbonKeyCode: 65432, carbonModifiers: 6144)
    for (choice, name) in [(SourceShortcut.default, "default"), (.custom(custom), "custom"), (.disabled, "disabled")] {
        preferences.sourceShortcut = choice
        let report = DiagnosticSummary(clock: clock, processStartedAt: clock.now, preferences: preferences,
                                       capture: .active, access: .notGranted).report
        #expect(report.split(whereSeparator: \.isWhitespace).contains("sourceShortcut=\(name)"))
        for forbidden in ["65432", "6144", "private.app", "private.query"] {
            #expect(!report.contains(forbidden))
        }
    }
}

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
