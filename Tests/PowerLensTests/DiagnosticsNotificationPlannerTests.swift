import Foundation
import Testing
@testable import PowerLens

struct DiagnosticsNotificationPlannerTests {
    @Test
    func changingTheTitleDoesNotRepeatAnActiveDiagnostic() {
        let planner = DiagnosticsNotificationPlanner()
        let now = Date(timeIntervalSince1970: 1_000_000)
        let first = planner.plan(
            diagnostics: [DiagnosticItem(
                kind: .powerDeliveryShortfall,
                severity: .warning,
                title: "Power delivery shortfall",
                message: "English"
            )],
            lastNotified: [:],
            now: now
        )
        let translated = planner.plan(
            diagnostics: [DiagnosticItem(
                kind: .powerDeliveryShortfall,
                severity: .warning,
                title: "전력 공급 부족",
                message: "한국어"
            )],
            lastNotified: first.lastNotified,
            now: now.addingTimeInterval(60)
        )

        #expect(translated.notifications.isEmpty)
    }

    @Test
    func differentDiagnosticKindsDoNotShareADebounceRecord() {
        let planner = DiagnosticsNotificationPlanner()
        let result = planner.plan(
            diagnostics: [
                DiagnosticItem(
                    kind: .powerDeliveryShortfall,
                    severity: .warning,
                    title: "Warning",
                    message: "Power"
                ),
                DiagnosticItem(
                    kind: .temperatureHigh,
                    severity: .caution,
                    title: "Warning",
                    message: "Temperature"
                ),
            ],
            lastNotified: [:],
            now: Date(timeIntervalSince1970: 1_000_000)
        )

        #expect(result.notifications.map(\.body) == ["Power", "Temperature"])
    }

    private func item(
        _ title: String,
        severity: DiagnosticSeverity = .warning,
        kind: DiagnosticKind = .powerDeliveryShortfall
    ) -> DiagnosticItem {
        DiagnosticItem(kind: kind, severity: severity, title: title, message: "message for \(title)")
    }

    @Test
    func infoDiagnosticsAreNotNotified() {
        let planner = DiagnosticsNotificationPlanner()
        let now = Date(timeIntervalSince1970: 1_000_000)

        let result = planner.plan(
            diagnostics: [item("Power Flow Looks Healthy", severity: .info, kind: .healthy)],
            lastNotified: [:],
            now: now
        )

        #expect(result.notifications.isEmpty)
    }

    @Test
    func managedChargingInfoIsNotNotifiedAlongsideAWarning() {
        let planner = DiagnosticsNotificationPlanner()
        let now = Date(timeIntervalSince1970: 1_000_000)
        let managedChargingTitle = L10n.tr("status.manualLimit.active", "87%")
        let warningTitle = L10n.text(
            "diag.powerDeliveryShortfall.title"
        )

        let result = planner.plan(
            diagnostics: [
                item(managedChargingTitle, severity: .info, kind: .managedCharging),
                item(warningTitle),
            ],
            lastNotified: [:],
            now: now
        )

        #expect(result.notifications.map(\.title) == [warningTitle])
        #expect(Set(result.lastNotified.keys.map(\.kind)) == [.powerDeliveryShortfall])
    }

    @Test
    func managedChargingInfoDoesNotDisplacePowerWarnings() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 70,
            batteryCurrentA: -0.5,
            batteryPowerW: 6,
            adapterInputPowerW: 20,
            systemLoadW: 28,
            adapterMaxPowerW: 100,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )

        #expect(
            snapshot.diagnostics.map(\.severity)
                == [.warning, .info]
        )

        #expect(
            snapshot.diagnostics.prefix(1).map(\.title)
                == [
                    L10n.text("diag.powerDeliveryShortfall.title"),
                ]
        )
    }

    @Test
    func warningIsNotifiedThenDebounced() {
        let planner = DiagnosticsNotificationPlanner()
        let now = Date(timeIntervalSince1970: 1_000_000)

        let first = planner.plan(diagnostics: [item("Slow Charger Detected")], lastNotified: [:], now: now)
        #expect(first.notifications.count == 1)

        let second = planner.plan(
            diagnostics: [item("Slow Charger Detected")],
            lastNotified: first.lastNotified,
            now: now.addingTimeInterval(600)
        )
        #expect(second.notifications.isEmpty)
    }

    @Test
    func renotifiesAfterDebounceInterval() {
        let planner = DiagnosticsNotificationPlanner()
        let now = Date(timeIntervalSince1970: 1_000_000)

        let first = planner.plan(diagnostics: [item("Slow Charger Detected")], lastNotified: [:], now: now)
        let later = planner.plan(
            diagnostics: [item("Slow Charger Detected")],
            lastNotified: first.lastNotified,
            now: now.addingTimeInterval(31 * 60)
        )

        #expect(later.notifications.count == 1)
    }

    @Test
    func briefRecoveryDoesNotRearmAPowerNotification() {
        let planner = DiagnosticsNotificationPlanner()
        let now = Date(timeIntervalSince1970: 1_000_000)

        let first = planner.plan(diagnostics: [item("Slow Charger Detected")], lastNotified: [:], now: now)
        let cleared = planner.plan(diagnostics: [], lastNotified: first.lastNotified, now: now.addingTimeInterval(60))
        #expect(cleared.notifications.isEmpty)
        #expect(cleared.lastNotified == first.lastNotified)

        let recurred = planner.plan(
            diagnostics: [item("Slow Charger Detected")],
            lastNotified: cleared.lastNotified,
            now: now.addingTimeInterval(120)
        )
        #expect(recurred.notifications.isEmpty)
        let recovered = planner.plan(diagnostics: [], lastNotified: recurred.lastNotified, now: now.addingTimeInterval(123))
        let later = planner.plan(
            diagnostics: [item("Another shortfall")], lastNotified: recovered.lastNotified,
            now: now.addingTimeInterval(120 + 1800)
        )
        #expect(later.notifications.count == 1)
    }

    @Test
    func flappingOrContinuousShortfallsStayQuietUntilThirtyMinutesWithoutOne() {
        let planner = DiagnosticsNotificationPlanner()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let warning = item("Low input")
        var result = planner.plan(diagnostics: [warning], lastNotified: [:], now: start)
        var total = result.notifications.count
        for second in stride(from: 10, through: 7200, by: 10) {
            let cleared = second < 3600 && second.isMultiple(of: 40)
            result = planner.plan(
                diagnostics: cleared ? [] : [warning], lastNotified: result.lastNotified,
                now: start.addingTimeInterval(Double(second))
            )
            total += result.notifications.count
        }
        #expect(total == 1)
        let next = planner.plan(
            diagnostics: [warning], lastNotified: result.lastNotified, now: start.addingTimeInterval(9000)
        )
        #expect(next.notifications.count == 1)
    }

    @Test
    func aPowerCooldownDoesNotHideThermalEscalation() {
        let planner = DiagnosticsNotificationPlanner()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let power = item("Low input")
        let warm = item("Warm", severity: .caution, kind: .temperatureHigh)
        let hot = item("Hot", kind: .temperatureHigh)
        let first = planner.plan(diagnostics: [power, warm], lastNotified: [:], now: start)
        let second = planner.plan(diagnostics: [hot], lastNotified: first.lastNotified, now: start.addingTimeInterval(10))
        #expect(second.notifications.map(\.title) == ["Hot"])
        let third = planner.plan(diagnostics: [power, hot], lastNotified: second.lastNotified, now: start.addingTimeInterval(20))
        #expect(third.notifications.isEmpty)
    }

    /// Feeds one sample every 10 seconds and returns the titles sent.
    private func sent(minutes: Int, _ diagnostics: (Int) -> [DiagnosticItem]) -> [String] {
        let planner = DiagnosticsNotificationPlanner()
        let start = Date(timeIntervalSince1970: 1_000_000)
        var history: DiagnosticsNotificationPlanner.History = [:]
        return stride(from: 0, to: minutes * 60, by: 10).flatMap { second in
            let result = planner.plan(
                diagnostics: diagnostics(second), lastNotified: history, now: start.addingTimeInterval(Double(second))
            )
            history = result.lastNotified
            return result.notifications.map(\.title)
        }
    }

    @Test
    func aTemperatureAroundItsLimitAlertsOnce() {
        let warm = L10n.text("diag.temperatureWarm.title")
        func battery(_ celsius: Double) -> [DiagnosticItem] {
            makeTelemetrySnapshot(batteryTemperatureC: celsius).diagnostics.filter { $0.kind == .temperatureHigh }
        }
        let atLimit = battery(36.0), belowLimit = battery(35.9)
        #expect(atLimit.map(\.title) == [warm] && belowLimit.isEmpty)

        #expect(sent(minutes: 120) { $0.isMultiple(of: 20) ? atLimit : belowLimit } == [warm])
        // Normal for 29 minutes is still the same spell. Half an hour is not.
        #expect(sent(minutes: 60) { (600..<600 + 29 * 60).contains($0) ? belowLimit : atLimit } == [warm])
        #expect(sent(minutes: 60) { (600..<600 + 31 * 60).contains($0) ? belowLimit : atLimit } == [warm, warm])
    }

    @Test
    func aProblemThatLastsIsNotReportedAgain() {
        let worn = item("Worn", severity: .caution, kind: .batteryHealthWear)
        #expect(sent(minutes: 300) { _ in [worn] } == ["Worn"])
    }

    @Test
    func aHotBatteryAlertsOncePerHotSpell() {
        let warm = item("Warm", severity: .caution, kind: .temperatureHigh)
        let hot = item("Hot", kind: .temperatureHigh)
        // Warm, then hovering around the hot limit, then warm again.
        let titles = sent(minutes: 90) { second in
            switch second / 60 {
            case 0..<5, 25..<60: [warm]
            case 5..<25: [second.isMultiple(of: 20) ? hot : warm]
            default: [hot]
            }
        }
        #expect(titles == ["Warm", "Hot", "Hot"])
        // Cooling down from hot is no news.
        #expect(sent(minutes: 60) { [$0 < 600 ? hot : warm] } == ["Hot"])
    }
}
