import Foundation
import Testing
@testable import PowerLens

struct FullChargeExplanationTests {
    private typealias State = ChargingDecision.State

    private func sample(
        _ second: Int, _ state: State, level: Double = 100, input: Double = 12,
        battery: Double = 0, limit: Int? = 90
    ) -> TelemetrySnapshot {
        let policy = limit.map { ObservedChargingPolicyStatus.manualLimit(targetPercent: $0) } ?? .unavailable
        let date = Date(timeIntervalSince1970: 1_775_000_000 + Double(second))
        return makeTelemetrySnapshot(
            timestamp: date, batteryLevel: level, isCharging: battery < 0,
            batteryCurrentA: -battery / 12.25, batteryPowerW: battery,
            batteryPowerSource: .directTelemetry, adapterInputPowerW: input,
            systemLoadW: input + battery, adapterMaxPowerW: 25
        ).withChargingPolicyStatus(policy, decision: .init(state: state),
                                   estimatedCompletion: date.addingTimeInterval(3600))
    }

    @Test(arguments: [State.gauging, .userOverride])
    func explainsFullOnlyAtRestAtOneHundred(action: ChargingDecision.State) {
        var tracker = PowerStateTracker()
        let below = sample(0, action, level: 60)
        #expect(tracker.resolve(below).managedChargingState?.explainsChargingDecision != true)
        let charging = sample(3, action, battery: -4)
        #expect(charging.statusHeadline(resolvedState: tracker.resolve(charging)) == action.headline(level: 100))
        let title = L10n.text(action == .gauging ? "decision.gauging.completed" : "decision.override.completed")
        for second in stride(from: 6, through: 66, by: 3) {
            let reading = sample(second, action, battery: second == 9 ? 0.12 : 0)
            let state = tracker.resolve(reading)
            #expect(state.managedChargingState?.explainsChargingDecision == true)
            #expect(state.powerDeliveryState == .normal)
            #expect(reading.statusHeadline(resolvedState: state) == title)
        }
        let belowAgain = sample(69, action, level: 99)
        #expect(belowAgain.statusHeadline(resolvedState: tracker.resolve(belowAgain)) != title)
    }

    @Test(arguments: [90 as Int?, 100, nil])
    func onlyALowerKnownLimitIsMentionedAfterGauging(limit: Int?) {
        var tracker = PowerStateTracker()
        let s = sample(0, .gauging, limit: limit)
        let status = PowerStatusPresentation(snapshot: s, resolvedState: tracker.resolve(s))
        #expect(status.title == L10n.text("decision.gauging.completed"))
        #expect(status.subtitle.contains("90%") == (limit == 90))
        #expect(!status.subtitle.contains("100%"))
        #expect(!status.subtitle.contains(L10n.text("decision.finish")))
        if limit != 90 {
            #expect(status.subtitle == L10n.text("decision.gauging.completed.detail"))
        }
    }

    @Test(arguments: [State.gauging, .userOverride])
    func aBriefAssistKeepsTheFullExplanationWithoutDelayingAWarning(action: ChargingDecision.State) {
        var tracker = PowerStateTracker()
        let first = sample(0, action)
        let title = first.statusHeadline(resolvedState: tracker.resolve(first))
        #expect(title.contains("100%"))
        for second in stride(from: 3, through: 60, by: 3) {
            let longAssist = second >= 30
            let watts = longAssist ? 16.6 : ((second == 6 || second == 9) ? 5.6 : 0)
            let reading = sample(second, action, input: longAssist ? 22.8 : 11.7, battery: watts)
            let state = tracker.resolve(reading)
            #expect((state.powerDeliveryState == .sustainedShortfall) == (second >= 45))
            #expect((reading.statusHeadline(resolvedState: state) == title) == (second < 45))
        }
    }

    @Test(arguments: [State.gauging, .userOverride])
    func idleDischargeAboveTheLimitTakesOverFromAFullCharge(action: ChargingDecision.State) {
        var tracker = PowerStateTracker()
        for second in stride(from: 0, through: 60, by: 3) {
            let s = sample(second, action, input: 0.13, battery: 23.4)
            let state = tracker.resolve(s)
            #expect(state.managedChargingState == .reducingToLimit(targetPercent: 90))
            #expect(state.powerDeliveryState == .normal)
        }
    }

    @Test(arguments: [State.gauging, .manualLimit(.charging), .manualLimit(.cloaking)])
    func aWorkingAdapterCannotExcuseDischarge(action: ChargingDecision.State) {
        var tracker = PowerStateTracker()
        let level: Double = action == .gauging ? 100 : (action == .manualLimit(.charging) ? 50 : 89)
        for second in stride(from: 0, through: 60, by: 3) {
            let s = sample(second, action, level: level, input: 22.8,
                           battery: action == .manualLimit(.cloaking) ? 18.6 : 16.6)
            let state = tracker.resolve(s)
            #expect(state.managedChargingState?.explainsChargingDecision != true)
            #expect((state.powerDeliveryState == .sustainedShortfall) == (second >= 15))
        }
    }

    @Test
    func cloakingDoesNotOverrideChargingAndPausesKeepTheirOwnExplanations() {
        let charging = sample(0, .manualLimit(.cloaking), level: 88, input: 22.8, battery: -21.3)
        var tracker = PowerStateTracker()
        #expect(tracker.resolve(charging).externalPowerState == .charging)
        for (action, level, input) in [(State.manualLimit(.paused), 90.0, 23.3), (.optimized(.paused), 80, 12.8)] {
            let s = sample(3, action, level: level, input: input)
            #expect(s.statusHeadline(resolvedState: tracker.resolve(s)) == action.headline(level: level))
        }
    }

    @Test(arguments: [AppLanguage.english, .korean])
    func completedReasonsAreLocalized(language: AppLanguage) {
        for key in ["decision.gauging.completed", "decision.gauging.completed.detail",
                    "decision.gauging.completed.limit", "decision.override.completed", "decision.override.completed.detail"] {
            let text = language.bundle.localizedString(forKey: key, value: nil, table: "Localizable")
            #expect(text != key && !text.isEmpty)
            if key.hasSuffix(".completed") { #expect(text.contains("100%")) }
        }
    }
}
