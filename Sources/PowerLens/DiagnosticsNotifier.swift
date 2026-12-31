import Combine
import Foundation
import UserNotifications

@MainActor
protocol DiagnosticNotificationCenter {
    func authorization(_ result: @escaping @MainActor @Sendable (UNAuthorizationStatus) -> Void)
    func requestPermission()
    func post(_ request: UNNotificationRequest, completion: @escaping @MainActor @Sendable (Bool) -> Void)
}

private struct SystemDiagnosticNotificationCenter: DiagnosticNotificationCenter {
    func authorization(_ result: @escaping @MainActor @Sendable (UNAuthorizationStatus) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in result(status) }
        }
    }

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    func post(_ request: UNNotificationRequest, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        UNUserNotificationCenter.current().add(request) { error in
            let success = error == nil
            Task { @MainActor in completion(success) }
        }
    }
}

@MainActor
final class DiagnosticsNotifier {
    private let planner = DiagnosticsNotificationPlanner()
    private let center: any DiagnosticNotificationCenter
    private let enabled: () -> Bool
    private var lastNotified: DiagnosticsNotificationPlanner.History = [:]
    private var deliveryAttempts: [DiagnosticKind: UUID] = [:]
    private var pendingDiagnostics: [DiagnosticItem]?
    private var checkingAuthorization = false
    private var didRequestAuthorization = false

    init(
        center: any DiagnosticNotificationCenter = SystemDiagnosticNotificationCenter(),
        enabled: @escaping () -> Bool = { NotificationPreference.enabled }
    ) {
        self.center = center
        self.enabled = enabled
    }

    func observe(_ store: PowerLensStore) -> AnyCancellable {
        // Both publishers run on the main actor. Preserve their ordering so a
        // queued sample cannot restore a warning after the source changes.
        let changes = store.powerSourceInvalidations.sink { [weak self] in
            self?.pendingDiagnostics?.removeAll { $0.kind == .powerDeliveryShortfall }
        }
        let samples = store.diagnosticUpdates.sink { [weak self] diagnostics in
            self?.process(diagnostics: diagnostics)
        }
        return AnyCancellable {
            changes.cancel()
            samples.cancel()
        }
    }

    func process(diagnostics: [DiagnosticItem]) {
        // Coalesce samples while waiting. A late permission check must not
        // revive a cleared warning or outlive an opt-out.
        pendingDiagnostics = enabled() ? diagnostics : nil
        guard pendingDiagnostics != nil, !checkingAuthorization else { return }
        checkingAuthorization = true
        center.authorization { [weak self] status in
            guard let self else { return }
            checkingAuthorization = false
            guard let latest = pendingDiagnostics else { return }
            pendingDiagnostics = nil
            guard enabled() else { return }
            handle(diagnostics: latest, authorizationStatus: status)
        }
    }

    private func handle(diagnostics: [DiagnosticItem], authorizationStatus: UNAuthorizationStatus) {
        switch authorizationStatus {
        case .notDetermined:
            guard !didRequestAuthorization else { return }
            didRequestAuthorization = true
            center.requestPermission()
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
        for notification in result.notifications {
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body

            let attempt = UUID()
            let kind = notification.kind
            deliveryAttempts[kind] = attempt
            let request = UNNotificationRequest(
                identifier: kind == .powerDeliveryShortfall ? "powerlens.powerDeliveryShortfall" : attempt.uuidString,
                content: content,
                trigger: nil
            )
            center.post(request) { [weak self] success in
                guard let self, deliveryAttempts[kind] == attempt else { return }
                deliveryAttempts[kind] = nil
                if !success { lastNotified = lastNotified.filter { $0.key.kind != kind } }
            }
        }
    }
}
