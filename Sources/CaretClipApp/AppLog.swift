import CaretClipCore
import Foundation
import OSLog

extension DiagnosticCategory {
    var log: Logger { Logger(subsystem: AppIdentity.current.logSubsystem, category: rawValue) }
}

extension DiagnosticSummary {
    func exportedReport() async throws -> String {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(at: store.position(date: start))
        var summary = self
        for case let entry as OSLogEntryLog in entries {
            try Task.checkCancellation()
            summary.appendLog(date: entry.date, subsystem: entry.subsystem, category: entry.category, level: entry.level)
        }
        return summary.report
    }

    /// The export boundary never receives the message, even when private logging is enabled.
    mutating func appendLog(date: Date, subsystem: String, category: String, level: OSLogEntryLog.Level) {
        guard subsystem == AppIdentity.current.logSubsystem else { return }
        let severity: DiagnosticLevel = switch level {
        case .debug: .debug
        case .info: .info
        case .notice: .notice
        case .error: .error
        case .fault: .fault
        case .undefined: .undefined
        @unknown default: .undefined
        }
        append(date: date, category: category, level: severity)
    }
}
