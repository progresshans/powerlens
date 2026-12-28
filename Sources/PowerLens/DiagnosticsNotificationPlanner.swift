import Foundation

struct DiagnosticNotification: Equatable, Sendable {
    let kind: DiagnosticKind
    let title: String
    let body: String
}

/// Pure notification policy. The live warning and menu badge are independent.
struct DiagnosticsNotificationPlanner {
    struct Record: Equatable, Sendable {
        let severity: DiagnosticSeverity
        let timestamp: Date
    }

    typealias History = [DiagnosticKind: Record]
    var debounceInterval: TimeInterval = 30 * 60

    /// Power warnings belong to one incident until the Mac has gone 30 minutes
    /// without a confirmed shortfall. Brief gaps and changes of wording neither
    /// end the incident nor send reminders. Other alerts keep their own timer.
    func plan(
        diagnostics: [DiagnosticItem],
        lastNotified: History,
        now: Date
    ) -> (notifications: [DiagnosticNotification], lastNotified: History) {
        var updated: History = [:]
        if let power = lastNotified[.powerDeliveryShortfall], isRecent(power, now: now) {
            updated[.powerDeliveryShortfall] = power
        }

        var notifications: [DiagnosticNotification] = []
        for item in diagnostics where item.severity != .info {
            let previous = updated[item.kind] ?? lastNotified[item.kind]
            let record = Record(severity: item.severity, timestamp: now)
            if let previous, isRecent(previous, now: now),
               !(previous.severity == .caution && item.severity == .warning) {
                // Only a shortfall extends the quiet period while it persists.
                updated[item.kind] = item.kind == .powerDeliveryShortfall ? record : previous
                continue
            }

            updated[item.kind] = record
            notifications.append(DiagnosticNotification(kind: item.kind, title: item.title, body: item.message))
        }
        return (notifications, updated)
    }

    private func isRecent(_ record: Record, now: Date) -> Bool {
        let age = now.timeIntervalSince(record.timestamp)
        return age >= 0 && age < debounceInterval
    }
}
