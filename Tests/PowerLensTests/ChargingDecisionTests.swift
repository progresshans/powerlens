import Foundation
import Testing
@testable import PowerLens

@MainActor
struct ChargingDecisionTests {
    private let start = Date(timeIntervalSince1970: 1_775_000_000)
    private let configured = ObservedChargingPolicyStatus.manualLimit(targetPercent: 90, optimizedChargingEngaged: true)

    private func sample(
        _ seconds: Int, _ state: ChargingDecision.State?,
        policy: ObservedChargingPolicyStatus? = nil,
        level: Double = 82, input: Double = 0.14, battery: Double = 6.2, limit: UInt = 100,
        completion: Date? = nil, connected: Bool = true, rating: Double = 97
    ) -> TelemetrySnapshot {
        let reading = makeTelemetrySnapshot(
            timestamp: start.addingTimeInterval(Double(seconds)), batteryLevel: level,
            powerSource: connected ? .ac : .battery, isCharging: battery < 0, externalConnected: connected,
            batteryCurrentA: -battery / 12.25, batteryPowerW: battery, batteryPowerSource: .directTelemetry,
            adapterInputPowerW: input, systemLoadW: input + battery, adapterMaxPowerW: rating
        )
        let decision = state.map { ChargingDecision(state: $0, limit: limit) }
        return reading.withChargingPolicyStatus(policy ?? configured, decision: decision, estimatedCompletion: completion)
    }

    private func settled(_ make: (Int) -> TelemetrySnapshot) -> LiveTelemetryState {
        var tracker = PowerStateTracker()
        var live = LiveTelemetryState()
        for seconds in stride(from: 0, through: 60, by: 10) {
            let s = make(seconds)
            live.accept(.init(snapshot: s, activeEngine: .livePrecision), resolvedState: tracker.resolve(s), attemptedAt: s.timestamp)
        }
        return live
    }

    @Test
    func deliberateDischargeThenPauseExplainsWhyTheBatteryIsBelowTheSetting() throws {
        var tracker = PowerStateTracker()
        var live = LiveTelemetryState()
        let deadline = start.addingTimeInterval(7200)
        for i in 0...14 {
            let holding = i >= 7
            let s = sample(i * 10, .optimized(holding ? .paused : .discharging),
                           level: holding ? 80 : 82, input: holding ? 9 : 0.14,
                           battery: holding ? 0 : 6.2, completion: deadline)
            let state = tracker.resolve(s)
            live.accept(.init(snapshot: s, activeEngine: .livePrecision), resolvedState: state, attemptedAt: s.timestamp)
            let presentation = try #require(live.presentation)
            #expect(!live.menuBar.powerWarning)
            #expect(presentation.notice == nil)
            #expect(live.diagnostics.allSatisfy { $0.severity == .info })
            #expect(state.managedChargingState?.targetPercent == 90)
            let title = holding ? L10n.tr("decision.paused.level", "80%") : L10n.text("status.optimizedCharging.discharging")
            #expect(presentation.status.title == title)
            #expect(presentation.status.subtitle.contains("90%"))
            #expect(!presentation.status.subtitle.contains("100%"))
            #expect(presentation.status.subtitle.contains(L10n.text("decision.finish")))
            #expect(presentation.readings == PowerFlowReadings(snapshot: s.withChargingPolicyStatus(nil)))
            #expect(live.diagnostics.first?.title == presentation.status.title)
            #expect(live.diagnostics.first?.message == presentation.status.subtitle)
        }
    }

    @Test
    func explicitDecisionWorksBeyondTheOldHeuristicAndWithoutAReadableLimit() {
        let active = settled { sample($0, .optimized(.discharging), policy: .unavailable, level: 78, input: 1.2) }
        #expect(!active.menuBar.powerWarning)
        #expect(active.presentation?.status.title == L10n.text("status.optimizedCharging.discharging"))
        let paused = settled { sample($0, .optimized(.paused), level: 80, input: 9, battery: 0) }
        #expect(paused.presentation?.status.title == L10n.tr("decision.paused.level", "80%"))
        #expect(paused.presentation?.status.subtitle.contains(L10n.text("decision.finish")) == false)
    }

    @Test
    func explicitInactivityOverridesAStaleFlag() {
        for state in [ChargingDecision.State.notEngaged, .primed] {
            let live = settled { sample($0, state) }
            #expect(live.menuBar.powerWarning)
            #expect(live.diagnostics.contains { $0.kind == .powerDeliveryShortfall })
        }
    }

    @Test
    func missingOrNewNamesRequireIndependentEvidence() {
        for state in [ChargingDecision.State.unknown, .undefined, nil] {
            let optimized = settled { sample($0, state) }
            #expect(!optimized.menuBar.powerWarning)
            #expect(optimized.resolvedState?.managedChargingState == .optimizedDischarging(limitPercent: 90))
            let unexplained = settled { sample($0, state, policy: .manualLimit(targetPercent: 90)) }
            #expect(unexplained.menuBar.powerWarning)
            let realDeficit = settled { sample($0, state, input: 96, battery: 9) }
            #expect(realDeficit.menuBar.powerWarning)
        }
        let held = settled { sample($0, nil, level: 80, input: 10, battery: 0) }
        #expect(held.presentation?.status.title == L10n.text("status.optimizedCharging.holding"))
    }

    @Test
    func aKnownOptimizedDelayCanDisplayAnEstimateWithoutTheNameSelector() throws {
        let completion = start.addingTimeInterval(7200)
        for discharge in [true, false] {
            let live = settled {
                sample($0, nil, level: 80, input: discharge ? 0.14 : 9, battery: discharge ? 6.2 : 0,
                       completion: completion)
            }
            let status = try #require(live.presentation?.chargingExplanation)
            #expect(status.subtitle.contains(L10n.text("decision.finish")))
            #expect(status.subtitle.contains("90%"))
            #expect(!live.menuBar.powerWarning)
        }
        let scheduled = settled { sample($0, nil, policy: .optimizedCharging, completion: completion) }
        let explanation = try #require(scheduled.presentation?.chargingExplanation)
        #expect(explanation.subtitle.contains(L10n.text("decision.finish")))
        #expect(!explanation.subtitle.contains("%"))
        #expect(explanation.capsuleTitle == L10n.text("capsule.connected"))
        for missing in [nil, Double.nan, -1, 101] {
            #expect(ChargingDecision.State.optimized(.paused).headline(level: missing) == L10n.text("status.optimizedCharging.holding"))
        }

        let unverified = settled {
            sample($0, nil, policy: .inactive, completion: completion)
        }
        #expect(unverified.menuBar.powerWarning)
        #expect(unverified.presentation?.chargingExplanation == nil)
    }

    @Test
    func aRealDeficitStillWinsAndDisconnectedSamplesDropTheAction() {
        for state in [ChargingDecision.State.optimized(.discharging), .optimized(.paused), .manualLimit(.discharging),
                      .optimizedLimit(.discharging), .optimized(.cloaking), .userOverride, .gauging] {
            let deficit = settled { sample($0, state, input: 95, battery: 13) }
            #expect(deficit.menuBar.powerWarning)
            #expect(deficit.presentation?.status.title == L10n.text("status.title.shortfall"))
            let disconnected = sample(0, state, connected: false)
            #expect(disconnected.chargingDecision == nil)
            #expect(disconnected.managedChargingState == nil)
        }
    }

    @Test
    func anExplicitEndRearmsPhysicalEvidenceEvenIfTheOldFlagIsStale() {
        var tracker = PowerStateTracker()
        for i in 0...7 {
            let s = sample(i * 10, i < 4 ? .optimized(.discharging) : .notEngaged)
            let resolved = tracker.resolve(s)
            if i < 4 { #expect(resolved.powerDeliveryState == .normal) }
            if i >= 6 { #expect(resolved.powerDeliveryState == .sustainedShortfall) }
        }
    }

    @Test
    func everyObservedStateHasAnExplicitInterpretation() throws {
        typealias State = ChargingDecision.State
        let cases: [(String, State)] = [
            ("Undefined", .undefined), ("NotEngaged", .notEngaged),
            ("ChargingToFull", .chargingToFull), ("ChargingToFullDueToUserOverride", .userOverride),
            ("ChargingToFullAfterEngagement", .resuming),
            ("ChargingToOBC", .optimized(.charging)), ("PausedForOBC", .optimized(.paused)),
            ("CloakingForOBC", .optimized(.cloaking)), ("DischargingToOBC", .optimized(.discharging)),
            ("ChargingToOptimzedLimit", .optimizedLimit(.charging)),
            ("PausedForOptimzedLimit", .optimizedLimit(.paused)),
            ("CloakingForOptimzedLimit", .optimizedLimit(.cloaking)),
            ("DischargingToOptimzedLimit", .optimizedLimit(.discharging)),
            ("ChargingToMCL", .manualLimit(.charging)), ("PausedForMCL", .manualLimit(.paused)),
            ("CloakingForMCL", .manualLimit(.cloaking)), ("DischargingToMCL", .manualLimit(.discharging)),
            ("NotEngagedButPrimedForChargeLimit", .primed), ("ChargingUpForGauging", .gauging),
        ]
        for (name, state) in cases {
            #expect(State(systemName: name) == state)
            #expect(State(systemName: name.replacingOccurrences(of: "Optimzed", with: "Optimized")) == state)
            guard let phase = state.phase else {
                #expect(state.headline(level: nil) == nil)
                continue
            }
            let input = phase == .discharging ? 0.1 : 20
            let level = phase == .discharging ? 95.0 : 82.0
            let battery = phase == .charging ? -11.0 : (phase == .discharging ? 8.0 : 0)
            let live = settled { sample($0, state, level: level, input: input, battery: battery, limit: 85) }
            let presentation = try #require(live.presentation)
            #expect(presentation.status.title == state.headline(level: level))
            #expect(presentation.chargingExplanation == presentation.status)
            #expect(!presentation.status.subtitle.isEmpty)
            #expect(!live.menuBar.powerWarning)
            #expect(!presentation.status.subtitle.contains("100%") || state == .chargingToFull)
            if case .optimizedLimit = state {
                #expect(presentation.status.subtitle.contains("85%"))
                #expect(!presentation.status.subtitle.contains("90%"))
            } else {
                #expect(presentation.status.subtitle.contains("90%"))
            }
        }
        for name in ["", "Unknown(19)", "PausedForOBCTomorrow", "DischargingToUnconfirmed"] {
            #expect(State(systemName: name) == .unknown)
        }
    }

    @Test
    func decisionGraceExpiresAndNeverCrossesLimitsGapsOrDisconnects() {
        let old = ObservedChargingPolicyStatus.manualLimit(targetPercent: 90)
        var t = PowerStateTracker()
        let first = t.resolve(sample(0, .optimized(.discharging), policy: old))
        let expected = first.managedChargingState
        #expect(expected?.isManagedDischarge == true)
        #expect(t.resolve(sample(10, nil, policy: old)).managedChargingState == expected)
        #expect(t.resolve(sample(25, nil, policy: old)).managedChargingState == expected)
        #expect(t.resolve(sample(26, nil, policy: old)).managedChargingState != expected)
        _ = t.resolve(sample(30, .optimized(.discharging), policy: old))
        #expect(t.resolve(sample(33, nil, policy: .manualLimit(targetPercent: 88))).managedChargingState != expected)
        _ = t.resolve(sample(36, .optimized(.discharging), policy: old))
        _ = t.resolve(sample(40, nil, policy: old, connected: false))
        #expect(t.resolve(sample(42, nil, policy: old)).managedChargingState != expected)
        _ = t.resolve(sample(45, .optimized(.discharging), policy: old))
        #expect(t.resolve(sample(75, nil, policy: old)).managedChargingState != expected)
    }

    @Test
    func contradictoryReadingsCannotClaimAManagedDischargeOrAnOverride() {
        let charging = settled { sample($0, .optimized(.discharging), input: 30, battery: -10) }
        #expect(charging.presentation?.chargingExplanation == nil)
        #expect(charging.resolvedState?.externalPowerState == .charging)
        for state in [ChargingDecision.State.optimized(.cloaking), .optimized(.paused), .userOverride] {
            let assist = settled { sample($0, state, input: 25, battery: 13) }
            #expect(assist.menuBar.powerWarning)
            #expect(assist.presentation?.chargingExplanation == nil)
        }
    }

    /// The parts of the interface that flip when an explanation comes and goes.
    private func shown(_ live: LiveTelemetryState) throws -> [String] {
        let presentation = try #require(live.presentation)
        return [presentation.status.title, presentation.status.capsuleTitle, live.menuBar.symbolName,
                presentation.chargingExplanation?.title ?? "no explanation"]
    }

    @Test(arguments: [ChargingDecision.State.manualLimit(.paused), .optimized(.paused), .optimizedLimit(.paused)])
    func aBriefLoadSpikeLeavesAReportedPauseInPlace(state: ChargingDecision.State) throws {
        var tracker = PowerStateTracker()
        var live = LiveTelemetryState()
        var steady: [String] = []
        for i in 0...20 {
            let spike = i == 10 || i == 11
            let s = sample(i * 3, state, level: 90, input: 11.7, battery: spike ? 5.6 : 0, limit: 85)
            live.accept(.init(snapshot: s, activeEngine: .livePrecision), resolvedState: tracker.resolve(s), attemptedAt: s.timestamp)
            if i == 0 { steady = try shown(live) }
            #expect(try shown(live) == steady)
            #expect(live.presentation?.chargingExplanation != nil)
            #expect(!live.menuBar.powerWarning)
            // The assist is still named, without replacing the explanation.
            #expect(live.resolvedState?.powerDeliveryState == (spike ? .transientBatteryAssist : .normal))
            let key = state == .optimized(.paused)
                ? "status.subheadline.optimizedCharging.transientAssist" : "status.subheadline.manualLimit.transientAssist"
            #expect((live.presentation?.status.subtitle == L10n.text(key)) == spike)
        }
    }

    @Test
    func aFreshOptimizedGoalReplacesThePriorGoalEvenDuringTheSamePause() {
        var tracker = PowerStateTracker()
        for (time, goal) in [(0, 85), (3, 89)] {
            let s = sample(time, .optimizedLimit(.paused), input: 12, battery: 0, limit: UInt(goal))
            #expect(tracker.resolve(s).managedChargingState?.targetPercent == goal)
        }
    }

    @Test
    func oneCalmReadingDoesNotEndAReportedDischarge() throws {
        var tracker = PowerStateTracker()
        var live = LiveTelemetryState()
        var steady: [String] = []
        for i in 0...20 {
            let s = sample(i * 3, .optimized(.discharging), battery: i == 10 ? 0 : 6.2)
            live.accept(.init(snapshot: s, activeEngine: .livePrecision), resolvedState: tracker.resolve(s), attemptedAt: s.timestamp)
            if i == 0 { steady = try shown(live) }
            #expect(try shown(live) == steady)
            #expect(live.resolvedState?.powerDeliveryState == .normal)
        }
    }

    @Test(arguments: [true, false])
    func lightDischargeNeverBecomesAPluggedHold(reported: Bool) throws {
        var tracker = PowerStateTracker()
        var live = LiveTelemetryState()
        for second in stride(from: 0, through: 60, by: 3) {
            let battery = !reported || (second / 18).isMultiple(of: 2) ? 1.4 : 6.0
            let s = sample(second, reported ? .manualLimit(.discharging) : nil, level: 95,
                           input: 0.13, battery: battery)
            live.accept(.init(snapshot: s, activeEngine: .livePrecision),
                        resolvedState: tracker.resolve(s), attemptedAt: s.timestamp)
            let status = try #require(live.presentation?.status)
            #expect(status.capsuleTitle == L10n.text("capsule.connected"))
            #expect(live.menuBar.symbolName == ExternalPowerState.connected.menuBarSymbolName)
            if reported || second >= 15 {
                #expect(live.resolvedState?.managedChargingState?.isManagedDischarge == true)
            }
        }
    }

    @Test(arguments: [-5.0, 6.2])
    func aContradictedDischargeEndsWithTheBadge(battery: Double) throws {
        var tracker = PowerStateTracker()
        _ = tracker.resolve(sample(0, .manualLimit(.discharging), level: 95))
        let next = sample(3, .manualLimit(.discharging), level: 95, input: 18, battery: battery)
        let state = tracker.resolve(next)
        var live = LiveTelemetryState()
        live.accept(.init(snapshot: next, activeEngine: .livePrecision), resolvedState: state, attemptedAt: next.timestamp)
        let status = try #require(live.presentation?.status)
        #expect(state.managedChargingState == .limitConfigured(targetPercent: 90))
        #expect(live.presentation?.chargingExplanation == nil)
        #expect(live.menuBar.batteryBadge == (battery < 0 ? .chargingBolt : .pluggedHolding))
        #expect(status.title == L10n.text(battery < 0 ? "status.title.charging" : "status.title.assist"))
    }

    @Test(arguments: [ObservedChargingPolicyStatus.manualLimit(targetPercent: 90), .inactive])
    func pauseRequiresSixSecondsOfChargingAfterAnAssist(policy: ObservedChargingPolicyStatus) {
        var tracker = PowerStateTracker()
        // The first charging sample follows nine seconds of assistance.
        // A dip back to discharge must also restart the charging clock.
        for (index, watts) in [0.0, 6, 6, 6, -5, 6, -5, -5, -5].enumerated() {
            let s = sample(index * 3, .optimized(.paused), policy: policy, input: 20, battery: watts)
            let state = tracker.resolve(s)
            #expect((state.managedChargingState?.isHolding == true) == (index < 8))
            #expect(state.externalPowerState == (index < 8 ? .holding : .charging))
        }
    }

    @Test
    func aLastingShortfallStillWarnsOnTimeDuringAReportedPause() {
        var tracker = PowerStateTracker()
        for second in stride(from: 0, through: 60, by: 3) {
            let assisting = second >= 30
            let state = tracker.resolve(sample(second, .manualLimit(.paused), level: 90,
                                               input: 25, battery: assisting ? 13 : 0))
            // Fifteen seconds, the same as without a reported action.
            #expect((state.powerDeliveryState == .sustainedShortfall) == (second >= 45))
            #expect((state.externalPowerState == .holding) == (second < 45))
        }
    }

    @Test(arguments: [ObservedChargingPolicyStatus.manualLimit(targetPercent: 90), .optimizedCharging, .inactive])
    func aBatteryThatKeepsChargingEndsAReportedPause(policy: ObservedChargingPolicyStatus) {
        var tracker = PowerStateTracker()
        for second in stride(from: 0, through: 60, by: 3) {
            let charging = second >= 30
            let state = tracker.resolve(sample(second, .optimized(.paused), policy: policy, level: 85,
                                               input: 30, battery: charging ? -12 : 0))
            // Never stuck, also without a configured limit to fall back to.
            #expect((state.managedChargingState?.explainsChargingDecision == true) == (second < 36))
            #expect(state.externalPowerState == (second < 36 ? .holding : .charging))
        }
    }

    @Test
    func aNewReportReplacesTheOldOneAtOnceEvenDuringASpike() {
        for next in [ChargingDecision.State.notEngaged, .primed, .userOverride, .manualLimit(.charging)] {
            var tracker = PowerStateTracker()
            for second in stride(from: 0, through: 30, by: 3) {
                _ = tracker.resolve(sample(second, .manualLimit(.paused), level: 90, input: 20, battery: second == 30 ? 5.6 : 0))
            }
            let changed = tracker.resolve(sample(33, next, level: 90, input: 20, battery: 5.6))
            #expect(changed.managedChargingState == .limitConfigured(targetPercent: 90))
        }
    }

    @Test
    func recoveringShortfallDoesNotShowAConflictingDischargeExplanation() {
        var tracker = PowerStateTracker()
        var live = LiveTelemetryState()
        for t in stride(from: 0, through: 24, by: 3) {
            let s = t < 18
                ? sample(t, nil, input: 19, battery: 5.3, rating: 20)
                : sample(t, .optimized(.discharging), input: 0.14, battery: 7.5, rating: 20)
            live.accept(.init(snapshot: s, activeEngine: .livePrecision),
                        resolvedState: tracker.resolve(s), attemptedAt: s.timestamp)
            if (15..<24).contains(t) {
                #expect(live.menuBar.powerWarning)
                #expect(live.presentation?.diagnostics.contains { $0.kind == .powerDeliveryShortfall } == true)
                #expect(live.presentation?.chargingExplanation == nil)
                if t >= 18 {
                    #expect(live.resolvedState?.managedChargingState?.isManagedDischarge == true)
                    #expect(live.presentation?.diagnostics.contains { $0.kind == .managedCharging } == false)
                }
            }
        }
        #expect(!live.menuBar.powerWarning)
        #expect(live.presentation?.chargingExplanation?.title == L10n.text("status.optimizedCharging.discharging"))
    }

    @Test
    func batteryCardKeepsTheUserLimitAcrossActionsAndBriefReadFailures() {
        var tracker = PowerStateTracker()
        var live = LiveTelemetryState()
        for t in stride(from: 0, through: 21, by: 3) {
            let s = sample(t, .optimizedLimit(.paused), policy: t == 0 ? configured : .unavailable,
                           level: 85, input: 12, battery: 0, limit: 85)
            live.accept(.init(snapshot: s, activeEngine: .livePrecision),
                        resolvedState: tracker.resolve(s), attemptedAt: s.timestamp)
            #expect(live.presentation?.configuredLimitPercent == (t <= 18 ? 90 : nil))
            #expect(live.presentation?.status.subtitle.contains("85%") == true)
        }
        let unplugged = sample(24, nil, connected: false)
        live.accept(.init(snapshot: unplugged, activeEngine: .livePrecision),
                    resolvedState: tracker.resolve(unplugged), attemptedAt: unplugged.timestamp)
        #expect(live.presentation?.configuredLimitPercent == 90)
        let missing = sample(27, nil, policy: .unavailable, connected: false)
        #expect(tracker.resolve(missing).configuredLimitPercent == 90)
        let disabled = sample(30, nil, policy: .inactive, connected: false)
        #expect(tracker.resolve(disabled).configuredLimitPercent == nil)
    }

    @Test
    func completionCannotCarryAcrossAnActionChange() throws {
        let paused = sample(0, .optimized(.paused), input: 8, battery: 0, completion: start.addingTimeInterval(7200))
        let resumed = sample(10, .resuming, input: 24, battery: -10)
        var tracker = PowerStateTracker()
        let first = tracker.resolve(paused)
        #expect(paused.statusSubheadline(resolvedState: first).contains(L10n.text("decision.finish")))
        let next = tracker.resolve(resumed)
        #expect(resumed.statusHeadline(resolvedState: next) == L10n.text("decision.resumed"))
        #expect(!resumed.statusSubheadline(resolvedState: next).contains(L10n.text("decision.finish")))
        let missing = sample(20, .optimized(.paused), input: 9, battery: 0, completion: start)
        let latest = tracker.resolve(missing)
        #expect(!missing.statusSubheadline(resolvedState: latest).contains(L10n.text("decision.finish")))
    }
}
