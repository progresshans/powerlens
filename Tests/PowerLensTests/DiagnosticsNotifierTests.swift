import Testing
import UserNotifications
@testable import PowerLens

@MainActor
struct DiagnosticsNotifierTests {
    private final class Center: DiagnosticNotificationCenter {
        var enabled = true
        var checks: [@MainActor @Sendable (UNAuthorizationStatus) -> Void] = []
        var sent: [UNNotificationRequest] = []
        var completions: [@MainActor @Sendable (Bool) -> Void] = []
        var prompts = 0

        func authorization(_ result: @escaping @MainActor @Sendable (UNAuthorizationStatus) -> Void) {
            checks.append(result)
        }

        func requestPermission() { prompts += 1 }

        func post(_ request: UNNotificationRequest, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
            sent.append(request)
            completions.append(completion)
        }

        func respond(_ status: UNAuthorizationStatus = .authorized) {
            checks.removeFirst()(status)
        }
    }

    private let power = DiagnosticItem(kind: .powerDeliveryShortfall, severity: .warning, title: "Power", message: "Low input")

    @Test
    func lateAuthorizationUsesOnlyTheLatestSampleAndHonorsOptOut() {
        let center = Center()
        let notifier = DiagnosticsNotifier(center: center, enabled: { center.enabled })
        notifier.process(diagnostics: [power])
        notifier.process(diagnostics: [])
        #expect(center.checks.count == 1)
        center.respond()
        #expect(center.sent.isEmpty)
        notifier.process(diagnostics: [power])
        center.enabled = false
        center.respond()
        notifier.process(diagnostics: [power])
        #expect(center.checks.isEmpty && center.sent.isEmpty)
        center.enabled = true
        notifier.process(diagnostics: [power])
        center.respond()
        #expect(center.sent.map(\.content.title) == ["Power"])
    }

    @Test
    func aDeniedOrFailedSubmissionCannotConsumeTheQuietPeriod() {
        let center = Center()
        let notifier = DiagnosticsNotifier(center: center, enabled: { true })
        for status in [UNAuthorizationStatus.notDetermined, .notDetermined, .denied, .authorized] {
            notifier.process(diagnostics: [power])
            center.respond(status)
        }
        #expect(center.prompts == 1)
        #expect(center.sent.count == 1)
        center.completions.removeFirst()(false)
        for diagnostics in [[power], [], [power], [power]] {
            notifier.process(diagnostics: diagnostics)
            center.respond()
        }
        #expect(center.sent.count == 2)
        #expect(Set(center.sent.map(\.identifier)).count == 1)
    }

    @Test
    func staleFailureCannotClearANewerTemperatureWarning() {
        let center = Center()
        let notifier = DiagnosticsNotifier(center: center, enabled: { true })
        let warm = DiagnosticItem(kind: .temperatureHigh, severity: .caution, title: "Warm", message: "")
        let hot = DiagnosticItem(kind: .temperatureHigh, severity: .warning, title: "Hot", message: "")
        for diagnostic in [warm, hot] {
            notifier.process(diagnostics: [diagnostic])
            center.respond()
        }
        #expect(center.sent.map(\.content.title) == ["Warm", "Hot"])
        center.completions.removeFirst()(false)
        notifier.process(diagnostics: [hot])
        center.respond()
        #expect(center.sent.count == 2)
    }
}
