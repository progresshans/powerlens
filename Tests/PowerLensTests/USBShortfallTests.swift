import Foundation
import Testing
@testable import PowerLens

struct USBShortfallTests {
    private func sample(
        _ outputs: [Double]?, at offset: TimeInterval = 0, pending: Bool = false,
        input: Double = 19, total: Double = 24.3, battery: Double = 5.3,
        policy: ObservedChargingPolicyStatus? = nil
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: Date(timeIntervalSince1970: 1_775_000_000 + offset),
            batteryLevel: 85, batteryCurrentA: -battery / 12.25, batteryPowerW: battery,
            adapterInputPowerW: input, systemLoadW: total, powerMeasurementSetSource: .smc,
            adapterMaxPowerW: 20, chargingPolicyStatus: policy,
            portPowerOutputs: outputs?.enumerated().map { index, watts in
                .init(portIndex: index + 1, watts: watts, voltageV: nil, currentA: nil,
                      allocatedW: nil, deviceName: "Private device")
            },
            pendingPortOutputs: pending ? [.init(portIndex: 5, deviceName: "Pending device")] : []
        )
    }

    @Test(arguments: [
        ([7.8], "7.8W", true), ([4.4, 3.4], "7.8W", true), ([1.2], "1.2W", false),
        ([5.3], "5.3W", false), ([5.32], "5.3W", false),
        // The displayed sum exceeds the deficit but the unrounded sum does not.
        ([2.551, 2.551, 0.151], "5.4W", false),
    ])
    func adviceRequiresBothTheMeasuredAndDisplayedGapToBeCovered(
        ports: [Double], shown: String, suggestsSeparatePower: Bool
    ) throws {
        let snapshot = sample(ports)
        let item = try #require(snapshot.diagnostics.first { $0.kind == .powerDeliveryShortfall })
        let detail = L10n.tr("diag.powerDeliveryShortfall.withUSB", "19.0W", "24.3W", shown)
        let advice = L10n.text("diag.powerDeliveryShortfall.usbAdvice")
        #expect(item.message == (suggestsSeparatePower ? detail + " " + advice : detail))
        #expect(!item.message.contains("Private device"))
        #expect(item.severity == .warning)
    }

    @Test(arguments: [
        (19.100, 24.240, [2.651, 2.489], "19.1W", "24.2W", "5.2W"),
        (19.041, 24.359, [5.363], "19.0W", "24.4W", "5.4W"),
    ])
    func adviceRequiresStrictHeadroomInMilliwattsAndInThePrintedNumbers(
        input: Double, total: Double, ports: [Double], printedInput: String, printedTotal: String, printedUSB: String
    ) throws {
        let snapshot = sample(ports, input: input, total: total, battery: total - input)
        let warning = try #require(snapshot.diagnostics.first { $0.kind == .powerDeliveryShortfall })
        #expect(warning.message == L10n.tr(
            "diag.powerDeliveryShortfall.withUSB", printedInput, printedTotal, printedUSB
        ))
    }

    @Test
    func pendingMissingOrInconsistentOutputKeepsTheOriginalWarning() throws {
        for snapshot in [sample(nil), sample([]), sample([], pending: true), sample([0.01]),
                         sample([24.3]), sample([25]), sample([12.19, 12.14])] {
            let warning = try #require(snapshot.diagnostics.first { $0.kind == .powerDeliveryShortfall })
            #expect(warning.message == L10n.tr("diag.powerDeliveryShortfall.message", "19.0W", "24.3W"))
        }
    }

    @Test(arguments: [([7.8], "7.8W", true), ([1.2], "1.2W", false), ([2.651, 2.489], "5.1W", false)])
    func aPendingPortMakesReportedOutputALowerBound(ports: [Double], minimum: String, advice: Bool) throws {
        let s = sample(ports, pending: true)
        let item = try #require(s.diagnostics.first { $0.kind == .powerDeliveryShortfall })
        let lowerBound = L10n.tr("diag.powerDeliveryShortfall.partialUSB", "19.0W", "24.3W", minimum)
        let suggestion = L10n.text("diag.powerDeliveryShortfall.usbAdvice")
        #expect(item.message == (advice ? lowerBound + " " + suggestion : lowerBound))
        #expect(s.recordedUSBOutputW == nil)
        for language in [AppLanguage.english, .korean] {
            let key = "diag.powerDeliveryShortfall.partialUSB"
            let format = language.bundle.localizedString(forKey: key, value: nil, table: "Localizable")
            #expect(format != key)
            #expect(format.components(separatedBy: "%@").count == 4)
        }
    }

    @Test
    func aLaterUSBReadingCannotChangeThePreviousWarningOrTriggerAnotherNotification() throws {
        var tracker = PowerStateTracker(configuration: .init(transientAssistGrace: 0, shortfallEvidenceConfirmation: 0))
        let planner = DiagnosticsNotificationPlanner()
        let first = sample(nil)
        let initial = tracker.resolve(first)
        let notices = planner.plan(diagnostics: first.diagnostics(resolvedState: initial),
                                   lastNotified: [:], now: first.timestamp)
        #expect(notices.notifications.count == 1)
        let calm = sample([7.8], at: 1, total: 19, battery: 0)
        let held = tracker.resolve(calm)
        #expect(held.confirmedShortfall == initial.confirmedShortfall)
        #expect(calm.diagnostics(resolvedState: held).first?.message == notices.notifications.first?.body)

        let later = sample([7.8], at: 3)
        let next = tracker.resolve(later)
        #expect(next.confirmedShortfall?.usbOutput?.watts == 7.8)
        let updated = later.diagnostics(resolvedState: next)
        #expect(updated.first?.message.contains("7.8W") == true)
        #expect(planner.plan(diagnostics: updated, lastNotified: notices.lastNotified,
                             now: later.timestamp).notifications.isEmpty)
    }

    @Test
    func anIdleAdapterOrManagedDischargeDoesNotImplicateUSB() {
        let advice = L10n.text("diag.powerDeliveryShortfall.usbAdvice")
        for input in [0.0, 0.9] {
            let idle = sample([8], input: input, total: 8.2, battery: 8.2 - input)
            #expect(!idle.diagnostics.contains { $0.message.contains(advice) })
        }
        var tracker = PowerStateTracker()
        for offset in [0.0, 10, 15, 20] {
            let managed = sample([6], at: offset, input: 0, total: 8.2, battery: 8.2,
                                 policy: .manualLimit(targetPercent: 90, optimizedChargingEngaged: true))
            let state = tracker.resolve(managed)
            #expect(state.confirmedShortfall == nil)
            #expect(!managed.diagnostics(resolvedState: state).contains { $0.kind == .powerDeliveryShortfall })
        }
    }

    @Test
    func disagreementWithTheDisplayedFlowKeepsTheNumbersButOmitsAdvice() throws {
        let mismatch = sample([6.2], battery: 7.4)
        let warning = try #require(mismatch.diagnostics.first { $0.kind == .powerDeliveryShortfall })
        #expect(warning.message == L10n.tr("diag.powerDeliveryShortfall.withUSB", "19.0W", "24.3W", "6.2W"))
    }

    @Test
    func bothLanguagesExplainTheShareWithoutNamingADevice() {
        for language in [AppLanguage.english, .korean] {
            let key = "diag.powerDeliveryShortfall.withUSB"
            let format = language.bundle.localizedString(forKey: key, value: nil, table: "Localizable")
            let text = String(format: format, locale: language.locale, arguments: ["19W", "24.3W", "7.8W"])
            for value in ["19W", "24.3W", "7.8W", "USB"] { #expect(text.contains(value)) }
            let advice = "diag.powerDeliveryShortfall.usbAdvice"
            #expect(language.bundle.localizedString(forKey: advice, value: nil, table: "Localizable").contains("USB"))
        }
    }
}
