import Foundation

struct DiagnosticNotification: Equatable, Sendable {
    let kind: DiagnosticKind
    let title: String
    let body: String
}

/// Pure notification policy. The live warning and menu badge are independent.
struct DiagnosticsNotificationPlanner {
    /// A battery that turns hot is news while it is already known to be warm,
    /// so each severity is an incident of its own.
    struct Incident: Hashable, Sendable {
        let kind: DiagnosticKind
        let severity: DiagnosticSeverity
    }

    /// When each incident that was reported was last seen.
    typealias History = [Incident: Date]
    var quietPeriod: TimeInterval = 30 * 60

    /// An incident lasts until 30 minutes pass without it. Neither a brief gap,
    /// such as a temperature hovering around its limit, nor a change of wording
    /// ends it, and it sends no reminders.
    func plan(
        diagnostics: [DiagnosticItem],
        lastNotified: History,
        now: Date
    ) -> (notifications: [DiagnosticNotification], lastNotified: History) {
        var updated = lastNotified.filter { isRecent($0.value, now: now) }
        var notifications: [DiagnosticNotification] = []

        for item in diagnostics where item.severity != .info {
            let incident = Incident(kind: item.kind, severity: item.severity)
            if updated[incident] == nil {
                notifications.append(DiagnosticNotification(kind: item.kind, title: item.title, body: item.message))
            }
            updated[incident] = now
            // A hot battery is also a warm one. Cooling down is no news.
            updated[Incident(kind: item.kind, severity: .caution)] = now
        }
        return (notifications, updated)
    }

    private func isRecent(_ lastSeen: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(lastSeen)
        return age >= 0 && age < quietPeriod
    }
}
