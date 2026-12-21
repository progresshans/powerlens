import Foundation
import UserNotifications

/// Thin bridge between the pure `DiagnosticsNotificationPlanner` and the system
/// notification center. Notifications are opt-in and only touch
/// `UNUserNotificationCenter` when the user has enabled them.
@MainActor
final class DiagnosticsNotifier {
    private let planner = DiagnosticsNotificationPlanner()
    private var lastNotified: DiagnosticsNotificationPlanner.History = [:]
    private var deliveryAttempts: [DiagnosticKind: UUID] = [:]
    private var pendingDiagnostics: [DiagnosticItem]?
    private var checkingAuthorization = false
    private var didRequestAuthorization = false

    func process(diagnostics: [DiagnosticItem]) {
        // A delayed authorization callback must not deliver a warning that
        // a newer sample has already cleared, or outlive an opt-out.
        pendingDiagnostics = NotificationPreference.enabled ? diagnostics : nil
        guard pendingDiagnostics != nil, !checkingAuthorization else { return }
        checkingAuthorization = true

        // Resolve authorization first so the debounce record is only written when
        // a notification can actually be delivered. Otherwise the first alert
        // would be suppressed for the debounce window while the permission prompt
        // is still pending.
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                guard let self else { return }
                checkingAuthorization = false
                guard let latest = pendingDiagnostics else { return }
                pendingDiagnostics = nil
                guard NotificationPreference.enabled else { return }
                handle(diagnostics: latest, authorizationStatus: status)
            }
        }
    }

    private func handle(diagnostics: [DiagnosticItem], authorizationStatus: UNAuthorizationStatus) {
        switch authorizationStatus {
        case .notDetermined:
            // Ask once; a later refresh will deliver alerts after the user responds.
            requestAuthorizationIfNeeded()
            return
        case .authorized, .provisional, .ephemeral:
            break
        case .denied:
            return
        @unknown default:
            return
        }

        let result = planner.plan(diagnostics: diagnostics, lastNotified: lastNotified, now: Date())
        lastNotified = result.lastNotified

        guard !result.notifications.isEmpty else {
            return
        }

        let center = UNUserNotificationCenter.current()
        for notification in result.notifications {
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body

            let attempt = UUID()
            deliveryAttempts[notification.kind] = attempt
            let request = UNNotificationRequest(
                identifier: notification.kind == .powerDeliveryShortfall
                    ? "powerlens.powerDeliveryShortfall" : attempt.uuidString,
                content: content,
                trigger: nil
            )
            center.add(request) { [weak self] error in
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, deliveryAttempts[notification.kind] == attempt else { return }
                    deliveryAttempts[notification.kind] = nil
                    if failed { lastNotified[notification.kind] = nil }
                }
            }
        }
    }

    private func requestAuthorizationIfNeeded() {
        guard !didRequestAuthorization else {
            return
        }

        didRequestAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }
}
