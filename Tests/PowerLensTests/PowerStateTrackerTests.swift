import Foundation
import Testing
@testable import PowerLens

struct PowerStateTrackerTests {
    private let start = Date(timeIntervalSince1970: 2_000_000_000)
    private let configuration = PowerStateHysteresisConfiguration()

    @Test
    func measuredDischargeOverridesAStaleChargingFlag() {
        let snapshot = assistSnapshot(
            at: 0,
            isCharging: true,
            batteryLevel: 80,
            policy: .manualLimit(targetPercent: 80)
        )

        #expect(snapshot.batteryFlowEvidence == .discharging)
        #expect(!snapshot.isBatteryChargingForDisplay)
        #expect(snapshot.externalPowerState != .charging)
    }

    @Test
    func conflictingMeasuredDirectionsAreNotCalledCharging() {
        let snapshot = makeTelemetrySnapshot(
            isCharging: true,
            batteryCurrentA: -1,
            batteryPowerW: -10
        )

        #expect(snapshot.batteryFlowEvidence == .conflicted)
        #expect(!snapshot.isBatteryChargingForDisplay)
        #expect(!snapshot.isBatteryDischargingForDisplay)
    }

    @Test
    func chargingFlagIsUsedOnlyWhenMeasurementsAreUnavailable() {
        let unavailable = makeTelemetrySnapshot(
            isCharging: true,
            batteryCurrentA: nil,
            batteryPowerW: nil
        )
        let measuredCalm = makeTelemetrySnapshot(
            isCharging: true,
            batteryCurrentA: 0,
            batteryPowerW: 0
        )

        #expect(unavailable.batteryFlowEvidence == .charging)
        #expect(measuredCalm.batteryFlowEvidence == .calm)
    }

    @Test
    func manualHoldSurvivesASingleOnePercentReductionSample() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        let established = tracker.resolve(calmSnapshot(at: 12))

        let transient = tracker.resolve(
            reductionSnapshot(
                at: 15,
                isCharging: true,
                batteryLevel: 81,
                policy: .manualLimit(targetPercent: 80)
            )
        )
        let recovered = tracker.resolve(calmSnapshot(at: 18))

        #expect(
            established.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(transient.batteryFlowEvidence == .discharging)
        #expect(
            transient.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(transient.powerDeliveryState == .normal)
        #expect(transient.externalPowerState == .holding)
        #expect(
            recovered.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(recovered.powerDeliveryState == .normal)
    }

    @Test
    func sustainedAssistEventuallyExitsManualHold() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        _ = tracker.resolve(calmSnapshot(at: 12))
        _ = tracker.resolve(assistSnapshot(at: 15))
        _ = tracker.resolve(assistSnapshot(at: 24))
        let snapshot = assistSnapshot(at: 30)
        let sustained = tracker.resolve(snapshot)

        #expect(sustained.powerDeliveryState == .sustainedShortfall)
        #expect(
            sustained.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(sustained.externalPowerState == .connected)
        #expect(
            snapshot.statusHeadline(resolvedState: sustained)
                == L10n.text("status.adapterBatteryAssist")
        )
        #expect(
            snapshot.statusSubheadline(resolvedState: sustained)
                == L10n.tr(
                    "status.subheadline.inputVsLoad",
                    Formatters.power(20),
                    Formatters.power(38)
                )
        )
    }

    @Test
    func transientAssistDoesNotBypassHeadlineStabilization() {
        var tracker = PowerStateTracker(configuration: configuration)
        let snapshot = assistSnapshot(
            at: 0,
            batteryLevel: 70,
            policy: .manualLimit(targetPercent: 80)
        )
        let resolved = tracker.resolve(snapshot)

        #expect(resolved.powerDeliveryState == .transientBatteryAssist)
        #expect(
            snapshot.statusHeadline(resolvedState: resolved)
                == L10n.text("status.externalPowerConnected")
        )
        #expect(
            snapshot.statusSubheadline(resolvedState: resolved)
                == L10n.text(
                    "status.subheadline.transientBatteryAssist"
                )
        )
    }

    @Test
    func confirmedModestShortfallTakesPriorityOverNeutralPolicyState() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(modestShortfallSnapshot(at: 0))
        _ = tracker.resolve(modestShortfallSnapshot(at: 10))
        let snapshot = modestShortfallSnapshot(at: 15)
        let sustained = tracker.resolve(snapshot)

        #expect(sustained.powerDeliveryState == .sustainedShortfall)
        #expect(
            sustained.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(
            snapshot.statusHeadline(resolvedState: sustained)
                == L10n.text("status.adapterBatteryAssist")
        )
        #expect(
            snapshot.statusSubheadline(resolvedState: sustained)
                == L10n.tr(
                    "status.subheadline.inputVsLoad",
                    Formatters.power(20),
                    Formatters.power(23)
                )
        )
    }

    @Test
    func reductionRequiresSustainedDischargeAboveTheTarget() {
        var tracker = PowerStateTracker(configuration: configuration)

        let first = tracker.resolve(
            reductionSnapshot(
                at: 0,
                batteryLevel: 90,
                policy: .manualLimit(targetPercent: 80)
            )
        )
        _ = tracker.resolve(
            reductionSnapshot(
                at: 10,
                batteryLevel: 90,
                policy: .manualLimit(targetPercent: 80)
            )
        )
        let beforeBoundary = tracker.resolve(
            reductionSnapshot(
                at: 14,
                batteryLevel: 90,
                policy: .manualLimit(targetPercent: 80)
            )
        )
        let confirmed = tracker.resolve(
            reductionSnapshot(
                at: 15,
                batteryLevel: 90,
                policy: .manualLimit(targetPercent: 80)
            )
        )

        #expect(
            first.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(
            beforeBoundary.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(
            confirmed.managedChargingState
                == .reducingToLimit(targetPercent: 80)
        )
        #expect(confirmed.powerDeliveryState == .normal)
    }

    @Test(arguments: [80, 87, 93])
    func reductionPersistsThroughTheSelectedTargetBoundary(
        targetPercent: Int
    ) {
        var tracker = PowerStateTracker(configuration: configuration)
        let policy = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: targetPercent
        )

        _ = tracker.resolve(
            reductionSnapshot(
                at: 0,
                batteryLevel: Double(targetPercent + 2),
                policy: policy
            )
        )
        let established = tracker.resolve(
            reductionSnapshot(
                at: 15,
                batteryLevel: Double(targetPercent + 2),
                policy: policy
            )
        )
        let onePercentAbove = tracker.resolve(
            reductionSnapshot(
                at: 18,
                batteryLevel: Double(targetPercent + 1),
                policy: policy
            )
        )
        let reachedTarget = tracker.resolve(
            reductionSnapshot(
                at: 21,
                batteryLevel: Double(targetPercent),
                policy: policy
            )
        )
        let settling = tracker.resolve(
            reductionSnapshot(
                at: 35,
                batteryLevel: Double(targetPercent),
                policy: policy
            )
        )
        let settledWithoutHold = tracker.resolve(
            reductionSnapshot(
                at: 36,
                batteryLevel: Double(targetPercent),
                policy: policy
            )
        )

        for resolved in [
            established,
            onePercentAbove,
            reachedTarget,
            settling,
        ] {
            #expect(
                resolved.managedChargingState
                    == .reducingToLimit(targetPercent: targetPercent)
            )
            #expect(resolved.powerDeliveryState == .normal)
        }
        #expect(
            settledWithoutHold.managedChargingState
                == .limitConfigured(targetPercent: targetPercent)
        )
        #expect(
            settledWithoutHold.powerDeliveryState
                == .transientBatteryAssist
        )
        #expect(settledWithoutHold.confirmedShortfall == nil)
    }

    @Test
    func reductionTransitionsToHoldAfterTargetFlowBecomesCalm() {
        var tracker = PowerStateTracker(configuration: configuration)

        _ = tracker.resolve(
            reductionSnapshot(at: 0, batteryLevel: 82)
        )
        _ = tracker.resolve(
            reductionSnapshot(at: 15, batteryLevel: 82)
        )
        let reachedTarget = tracker.resolve(
            calmSnapshot(at: 18, batteryLevel: 80)
        )
        let holding = tracker.resolve(
            calmSnapshot(at: 30, batteryLevel: 80)
        )

        #expect(
            reachedTarget.managedChargingState
                == .reducingToLimit(targetPercent: 80)
        )
        #expect(
            holding.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(holding.externalPowerState == .holding)
    }

    @Test(arguments: [Double?.some(12.25), nil])
    func inconsistentBatterySensorsCannotConfirmAChargerWarning(
        batteryVoltageV: Double?
    ) {
        var tracker = PowerStateTracker(configuration: configuration)

        func inconsistentSnapshot(at seconds: TimeInterval)
            -> TelemetrySnapshot {
            makeTelemetrySnapshot(
                timestamp: date(seconds),
                batteryLevel: 80,
                batteryVoltageV: batteryVoltageV,
                batteryCurrentA: -2.75,
                batteryPowerW: 0,
                batteryPowerSource: .directTelemetry,
                adapterInputPowerW: 11.5,
                systemLoadW: 16.1,
                adapterMaxPowerW: 100,
                chargingPolicyStatus: .manualLimit(targetPercent: 80)
            )
        }

        _ = tracker.resolve(inconsistentSnapshot(at: 0))
        _ = tracker.resolve(inconsistentSnapshot(at: 10))
        let snapshot = inconsistentSnapshot(at: 15)
        let resolved = tracker.resolve(snapshot)
        let diagnostics = snapshot.diagnostics(resolvedState: resolved)

        #expect(snapshot.hasConflictingBatteryPowerMeasurements)
        #expect(!snapshot.hasCorroboratedPowerDeliveryShortfall)
        #expect(resolved.batteryFlowEvidence == .discharging)
        #expect(resolved.powerDeliveryState == .unknown)
        #expect(resolved.confirmedShortfall == nil)
        #expect(
            snapshot.statusHeadline(resolvedState: resolved)
                == L10n.text("status.externalPowerConnected")
        )
        #expect(
            !diagnostics.contains {
                $0.kind == .powerDeliveryShortfall
            }
        )
    }

    @Test
    func confirmedAdapterShortfallIsNotCalledLimitReduction() {
        var tracker = PowerStateTracker(configuration: configuration)
        let first = saturatedAssistSnapshot(at: 0)
        let sustained = saturatedAssistSnapshot(at: 15)

        _ = tracker.resolve(first)
        _ = tracker.resolve(saturatedAssistSnapshot(at: 10))
        let resolved = tracker.resolve(sustained)

        #expect(first.hasClearAdapterCapacityShortfall)
        #expect(resolved.powerDeliveryState == .sustainedShortfall)
        #expect(
            resolved.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
    }

    @Test
    func optimizedHoldAlsoSurvivesTransientAssist() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(
            calmSnapshot(at: 0, policy: .optimizedCharging)
        )
        _ = tracker.resolve(
            calmSnapshot(at: 12, policy: .optimizedCharging)
        )
        let assist = assistSnapshot(
            at: 15,
            policy: .optimizedCharging
        )
        let transient = tracker.resolve(assist)

        #expect(transient.managedChargingState == .optimizedHold)
        #expect(transient.powerDeliveryState == .transientBatteryAssist)
        #expect(transient.externalPowerState == .holding)
        #expect(
            assist.statusSubheadline(resolvedState: transient)
                == L10n.text(
                    "status.subheadline.optimizedCharging.transientAssist"
                )
        )
    }

    @Test
    func optimizedActiveDoesNotExcuseSustainedAssistWithAWorkingAdapter() {
        var tracker = PowerStateTracker(configuration: configuration)
        let policy = ObservedChargingPolicyStatus.optimizedCharging

        _ = tracker.resolve(assistSnapshot(at: 0, policy: policy))
        _ = tracker.resolve(assistSnapshot(at: 10, policy: policy))
        let snapshot = assistSnapshot(at: 15, policy: policy)
        let resolved = tracker.resolve(snapshot)
        let diagnostics = snapshot.diagnostics(resolvedState: resolved)

        #expect(resolved.managedChargingState == .optimizedActive)
        #expect(resolved.powerDeliveryState == .sustainedShortfall)
        #expect(resolved.confirmedShortfall != nil)
        #expect(
            snapshot.statusHeadline(resolvedState: resolved)
                == L10n.text("status.adapterBatteryAssist")
        )
        #expect(
            diagnostics.contains {
                $0.kind == .powerDeliveryShortfall
            }
        )
    }

    @Test
    func optimizedDischargeBelowLimitNeverBecomesAShortfall() {
        var tracker = PowerStateTracker(configuration: configuration)
        let policy = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )

        var snapshot = optimizedDischargeSnapshot(at: 0, policy: policy)
        var resolved = tracker.resolve(snapshot)
        #expect(resolved.powerDeliveryState == .normal)
        #expect(
            resolved.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )

        for seconds in stride(from: 10.0, through: 90.0, by: 10.0) {
            snapshot = optimizedDischargeSnapshot(at: seconds, policy: policy)
            resolved = tracker.resolve(snapshot)
            #expect(resolved.powerDeliveryState == .normal)
            #expect(resolved.confirmedShortfall == nil)
        }

        #expect(
            resolved.managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )
        #expect(resolved.externalPowerState == .connected)

        let status = PowerStatusPresentation(
            snapshot: snapshot,
            resolvedState: resolved
        )
        #expect(status.tone == .charger)
        #expect(status.capsuleTitle == L10n.text("capsule.connected"))
        #expect(
            status.title
                == L10n.text("status.optimizedCharging.discharging")
        )
        #expect(
            status.subtitle
                == L10n.tr(
                    "status.subheadline.optimizedCharging.discharging",
                    Formatters.percent(90)
                )
        )

        let diagnostics = snapshot.diagnostics(resolvedState: resolved)
        #expect(
            !diagnostics.contains { $0.kind == .powerDeliveryShortfall }
        )
        #expect(
            PowerNotice.current(
                snapshot: snapshot,
                resolvedState: resolved,
                diagnostics: snapshot.diagnosticsExcludingPrimaryStatus(
                    diagnostics,
                    resolvedState: resolved
                )
            ) == nil
        )
    }

    @Test
    func idleAdapterDischargeWithoutOptimizedChargingStillWarns() {
        var tracker = PowerStateTracker(configuration: configuration)
        let policy = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90
        )

        var resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 0, policy: policy)
        )
        for seconds in stride(from: 10.0, through: 30.0, by: 10.0) {
            resolved = tracker.resolve(
                optimizedDischargeSnapshot(at: seconds, policy: policy)
            )
        }

        #expect(resolved.powerDeliveryState == .sustainedShortfall)
        #expect(
            resolved.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
    }

    @Test
    func warningClearsOnceOptimizedChargingIsObservedUnderTheLimit() {
        var tracker = PowerStateTracker(configuration: configuration)
        let limitOnly = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90
        )
        let engaged = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )

        var resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 0, policy: limitOnly)
        )
        for seconds in stride(from: 10.0, through: 30.0, by: 10.0) {
            resolved = tracker.resolve(
                optimizedDischargeSnapshot(at: seconds, policy: limitOnly)
            )
        }
        #expect(resolved.powerDeliveryState == .sustainedShortfall)

        // The warning leaves through the usual recovery confirmation.
        resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 40, policy: engaged)
        )
        #expect(resolved.powerDeliveryState == .sustainedShortfall)
        resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 50, policy: engaged)
        )
        #expect(resolved.powerDeliveryState == .normal)
        resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 60, policy: engaged)
        )
        #expect(resolved.powerDeliveryState == .normal)
        #expect(
            resolved.managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )
    }

    @Test
    func chargerThatStartsDeliveringWithoutKeepingUpWarnsOnceTheContextEnds() throws {
        var tracker = PowerStateTracker(configuration: configuration)
        let policy = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )

        var resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 0, policy: policy)
        )
        for seconds in stride(from: 10.0, through: 30.0, by: 10.0) {
            resolved = tracker.resolve(
                optimizedDischargeSnapshot(at: seconds, policy: policy)
            )
        }
        #expect(
            resolved.managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )

        // The charger starts delivering but cannot carry the Mac, so the
        // battery still helps: optimized charging no longer explains it.
        func strainedSnapshot(at seconds: TimeInterval) -> TelemetrySnapshot {
            makeTelemetrySnapshot(
                timestamp: date(seconds),
                batteryLevel: 86,
                batteryVoltageV: 12.4,
                batteryCurrentA: -1.6,
                batteryPowerW: 20,
                adapterInputPowerW: 20,
                systemLoadW: 40,
                adapterMaxPowerW: 100,
                chargingPolicyStatus: policy
            )
        }

        var warnedAt: TimeInterval?
        for seconds in stride(from: 40.0, through: 120.0, by: 5.0) {
            resolved = tracker.resolve(strainedSnapshot(at: seconds))
            if warnedAt == nil,
               resolved.powerDeliveryState == .sustainedShortfall {
                warnedAt = seconds
            }
        }

        // The confirmed managed discharge keeps its context for a while,
        // then the usual shortfall confirmation runs: the warning comes,
        // about half a minute after the charger started delivering.
        let warned = try #require(warnedAt)
        #expect(warned - 40 <= 35, "warned \(warned - 40) s after the change")
        #expect(resolved.powerDeliveryState == .sustainedShortfall)
        #expect(
            resolved.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
    }

    @Test
    func briefUnknownOptimizedChargingResolvesLikeTheLastAnswer() {
        let engaged = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )
        let unknown = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: nil
        )
        var steady = PowerStateTracker(configuration: configuration)
        var interrupted = PowerStateTracker(configuration: configuration)

        // One query fails in the middle of the confirmation. Nothing the
        // person sees may differ from a run where macOS answered every time.
        for seconds in stride(from: 0.0, through: 40.0, by: 10.0) {
            let policy = seconds == 10 ? unknown : engaged
            let expected = steady.resolve(
                optimizedDischargeSnapshot(at: seconds, policy: engaged)
            )
            let actual = interrupted.resolve(
                optimizedDischargeSnapshot(at: seconds, policy: policy)
            )
            #expect(actual == expected, "at \(seconds) s")
        }
        #expect(
            interrupted.resolve(
                optimizedDischargeSnapshot(at: 50, policy: engaged)
            ).managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )
    }

    /// A step in a charging-policy read sequence: the observed policy at a
    /// moment, and the policy the tracker should explain that sample with.
    private struct PolicyStep {
        let seconds: TimeInterval
        let observed: ObservedChargingPolicyStatus
        let effective: ObservedChargingPolicyStatus?
    }

    /// Feeds `steps` to a new tracker and checks the policy it explains each
    /// sample with.
    private func expectEffectivePolicies(
        _ steps: [PolicyStep],
        in name: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var tracker = PowerStateTracker(configuration: configuration)
        for step in steps {
            #expect(
                tracker.resolveEffectivePolicy(step.observed, at: date(step.seconds))
                    == step.effective,
                "\(name), at \(step.seconds) s",
                sourceLocation: sourceLocation
            )
        }
    }

    @Test(arguments: [
        "partial, then complete failures",
        "complete, then partial failures",
        "alternating failures",
        "a known answer restarts the grace",
    ])
    func optimizedChargingAnswerNeverOutlivesTheGraceFromItsFirstFailure(case name: String) {
        let engaged = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )
        let unknown = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: nil
        )
        let steps: [PolicyStep]
        switch name {
        case "partial, then complete failures":
            // The answer goes missing at 10 s, so it holds until 25 s. The
            // limit itself is unreadable from 20 s, so it holds until 35 s.
            steps = [
                PolicyStep(seconds: 0, observed: engaged, effective: engaged),
                PolicyStep(seconds: 10, observed: unknown, effective: engaged),
                PolicyStep(seconds: 20, observed: .unavailable, effective: engaged),
                PolicyStep(seconds: 30, observed: .unavailable, effective: unknown),
                PolicyStep(seconds: 40, observed: .unavailable, effective: nil),
            ]
        case "complete, then partial failures":
            steps = [
                PolicyStep(seconds: 0, observed: engaged, effective: engaged),
                PolicyStep(seconds: 10, observed: .unavailable, effective: engaged),
                PolicyStep(seconds: 20, observed: unknown, effective: engaged),
                PolicyStep(seconds: 30, observed: unknown, effective: unknown),
            ]
        case "alternating failures":
            // Each kind is short, but the answer has been missing since 5 s.
            steps = [
                PolicyStep(seconds: 0, observed: engaged, effective: engaged),
                PolicyStep(seconds: 5, observed: .unavailable, effective: engaged),
                PolicyStep(seconds: 10, observed: unknown, effective: engaged),
                PolicyStep(seconds: 15, observed: .unavailable, effective: engaged),
                PolicyStep(seconds: 20, observed: unknown, effective: engaged),
                PolicyStep(seconds: 25, observed: .unavailable, effective: unknown),
                PolicyStep(seconds: 30, observed: unknown, effective: unknown),
            ]
        case "a known answer restarts the grace":
            steps = [
                PolicyStep(seconds: 0, observed: engaged, effective: engaged),
                PolicyStep(seconds: 10, observed: unknown, effective: engaged),
                PolicyStep(seconds: 20, observed: engaged, effective: engaged),
                PolicyStep(seconds: 30, observed: unknown, effective: engaged),
                PolicyStep(seconds: 40, observed: unknown, effective: engaged),
                PolicyStep(seconds: 50, observed: unknown, effective: unknown),
            ]
        default:
            Issue.record("No steps for \"\(name)\"")
            return
        }

        expectEffectivePolicies(steps, in: name)
    }

    @Test
    func anOptimizedChargingAnswerIsNeverReusedForAnotherLimit() {
        let engaged = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )
        let unknownAt80 = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 80,
            optimizedChargingEngaged: nil
        )
        let unknownAt90 = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: nil
        )

        // The answer for 90 % says nothing about 80 %. Back at 90 %, still
        // within the grace from 10 s, the earlier answer is gone too.
        expectEffectivePolicies([
            PolicyStep(seconds: 0, observed: engaged, effective: engaged),
            PolicyStep(seconds: 10, observed: unknownAt80, effective: unknownAt80),
            PolicyStep(seconds: 20, observed: unknownAt90, effective: unknownAt90),
        ], in: "a different limit")
        // A limit turned off and on again starts without an answer.
        expectEffectivePolicies([
            PolicyStep(seconds: 0, observed: engaged, effective: engaged),
            PolicyStep(seconds: 10, observed: .inactive, effective: .inactive),
            PolicyStep(seconds: 20, observed: unknownAt90, effective: unknownAt90),
        ], in: "the limit turned off")
    }

    @Test
    func optimizedChargingThatStaysUnknownStopsExplainingAfterTheGrace() {
        var tracker = PowerStateTracker(configuration: configuration)
        let engaged = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )
        let unknown = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: nil
        )

        var resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 0, policy: engaged)
        )
        for seconds in stride(from: 10.0, through: 30.0, by: 10.0) {
            resolved = tracker.resolve(
                optimizedDischargeSnapshot(at: seconds, policy: engaged)
            )
        }
        #expect(
            resolved.managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )

        // macOS stops answering from 40 s. Within the grace the last answer
        // still holds.
        resolved = tracker.resolve(
            optimizedDischargeSnapshot(at: 40, policy: unknown)
        )
        #expect(
            resolved.managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )
        #expect(resolved.powerDeliveryState == .normal)

        // After it, unknown explains nothing, and the warning comes back.
        for seconds in stride(from: 50.0, through: 150.0, by: 10.0) {
            resolved = tracker.resolve(
                optimizedDischargeSnapshot(at: seconds, policy: unknown)
            )
        }
        #expect(
            resolved.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
        #expect(resolved.powerDeliveryState == .sustainedShortfall)
    }

    @Test
    func workingAdapterWarnsAtTheOptimizedConfirmationBoundary() {
        var tracker = PowerStateTracker(configuration: configuration)
        let policy = ObservedChargingPolicyStatus.optimizedCharging

        _ = tracker.resolve(calmSnapshot(at: 0, policy: policy))
        let holding = tracker.resolve(
            calmSnapshot(at: 12, policy: policy)
        )
        let firstAssist = tracker.resolve(
            assistSnapshot(at: 15, policy: policy)
        )
        _ = tracker.resolve(assistSnapshot(at: 24, policy: policy))
        let boundary = tracker.resolve(
            assistSnapshot(at: 30, policy: policy)
        )

        #expect(holding.managedChargingState == .optimizedHold)
        #expect(
            firstAssist.powerDeliveryState
                == .transientBatteryAssist
        )
        #expect(boundary.managedChargingState == .optimizedActive)
        #expect(boundary.powerDeliveryState == .sustainedShortfall)
        #expect(boundary.confirmedShortfall != nil)
    }

    @Test
    func clearAdapterSaturationCanCoexistWithOptimizedCharging() {
        var tracker = PowerStateTracker(configuration: configuration)

        func saturatedSnapshot(at seconds: TimeInterval)
            -> TelemetrySnapshot {
            makeTelemetrySnapshot(
                timestamp: date(seconds),
                batteryLevel: 76,
                batteryCurrentA: -1.6,
                batteryPowerW: 20,
                adapterInputPowerW: 20,
                systemLoadW: 40,
                adapterMaxPowerW: 20,
                chargingPolicyStatus: .optimizedCharging
            )
        }

        _ = tracker.resolve(saturatedSnapshot(at: 0))
        _ = tracker.resolve(saturatedSnapshot(at: 10))
        let resolved = tracker.resolve(saturatedSnapshot(at: 15))

        #expect(resolved.managedChargingState == .optimizedActive)
        #expect(resolved.powerDeliveryState == .sustainedShortfall)
        #expect(resolved.confirmedShortfall != nil)
    }

    @Test
    func aMissingRatingAloneCannotEndAnOptimizedShortfall() {
        var tracker = PowerStateTracker(configuration: configuration)

        func snapshot(
            at seconds: TimeInterval,
            adapterMaxPowerW: Double?
        ) -> TelemetrySnapshot {
            makeTelemetrySnapshot(
                timestamp: date(seconds),
                batteryLevel: 76,
                batteryCurrentA: -1.6,
                batteryPowerW: 20,
                adapterInputPowerW: 20,
                systemLoadW: 40,
                adapterMaxPowerW: adapterMaxPowerW,
                chargingPolicyStatus: .optimizedCharging
            )
        }

        _ = tracker.resolve(snapshot(at: 0, adapterMaxPowerW: 20))
        _ = tracker.resolve(snapshot(at: 10, adapterMaxPowerW: 20))
        let confirmed = tracker.resolve(
            snapshot(at: 15, adapterMaxPowerW: 20)
        )
        let firstUncertain = tracker.resolve(
            snapshot(at: 18, adapterMaxPowerW: nil)
        )
        let beforeRecovery = tracker.resolve(
            snapshot(at: 23, adapterMaxPowerW: nil)
        )
        let stillAssisting = tracker.resolve(
            snapshot(at: 24, adapterMaxPowerW: nil)
        )

        #expect(confirmed.powerDeliveryState == .sustainedShortfall)
        #expect(
            firstUncertain.powerDeliveryState == .sustainedShortfall
        )
        #expect(
            beforeRecovery.powerDeliveryState == .sustainedShortfall
        )
        #expect(
            firstUncertain.confirmedShortfall
                == confirmed.confirmedShortfall
        )
        #expect(stillAssisting.powerDeliveryState == .sustainedShortfall)
        #expect(stillAssisting.confirmedShortfall == confirmed.confirmedShortfall)
    }

    @Test
    func manualHoldSurvivesAChargingReboundButNotPersistentCharging() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        _ = tracker.resolve(calmSnapshot(at: 12))

        let rebound = tracker.resolve(chargingSnapshot(at: 15))
        let recovered = tracker.resolve(calmSnapshot(at: 18))

        #expect(
            rebound.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(rebound.externalPowerState == .holding)
        #expect(
            recovered.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )

        _ = tracker.resolve(chargingSnapshot(at: 21))
        let beforeBoundary = tracker.resolve(chargingSnapshot(at: 26))
        let confirmed = tracker.resolve(chargingSnapshot(at: 27))

        #expect(
            beforeBoundary.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(beforeBoundary.externalPowerState == .holding)
        #expect(
            confirmed.managedChargingState
                == .chargingToLimit(targetPercent: 80)
        )
        #expect(confirmed.externalPowerState == .charging)
    }

    @Test
    func manualHoldSurvivesBriefChargingBeyondLimit() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        let established = tracker.resolve(calmSnapshot(at: 12))

        let firstBeyond = tracker.resolve(
            chargingAboveLimitSnapshot(at: 15)
        )
        let beforeBoundary = tracker.resolve(
            chargingAboveLimitSnapshot(at: 20)
        )
        let confirmed = tracker.resolve(
            chargingAboveLimitSnapshot(at: 21)
        )

        #expect(
            established.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        for resolved in [firstBeyond, beforeBoundary] {
            #expect(
                resolved.managedChargingState
                    == .holdingAtLimit(targetPercent: 80)
            )
            #expect(resolved.externalPowerState == .holding)
        }
        #expect(
            confirmed.managedChargingState
                == .chargingBeyondLimit(targetPercent: 80)
        )
        #expect(confirmed.externalPowerState == .charging)
    }

    @Test
    func completedChargeBeyondLimitUsesRecoveryHysteresis() {
        var tracker = PowerStateTracker(configuration: configuration)
        let charging = tracker.resolve(
            chargingAboveLimitSnapshot(at: 0)
        )
        let firstCalm = tracker.resolve(
            calmAboveLimitSnapshot(at: 3)
        )
        let beforeBoundary = tracker.resolve(
            calmAboveLimitSnapshot(at: 8)
        )
        let settled = tracker.resolve(
            calmAboveLimitSnapshot(at: 9)
        )

        #expect(
            charging.managedChargingState
                == .chargingBeyondLimit(targetPercent: 80)
        )
        for resolved in [firstCalm, beforeBoundary] {
            #expect(
                resolved.managedChargingState
                    == .chargingBeyondLimit(targetPercent: 80)
            )
        }
        #expect(
            settled.managedChargingState
                == .aboveConfiguredLimit(targetPercent: 80)
        )
    }

    @Test
    func sustainedShortfallRequiresConfirmedRecoveryFromUnknownFlow() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(assistSnapshot(at: 0))
        _ = tracker.resolve(assistSnapshot(at: 10))
        let sustained = tracker.resolve(assistSnapshot(at: 15))
        let firstUnknown = tracker.resolve(conflictedSnapshot(at: 18))
        let persistentUnknown = tracker.resolve(conflictedSnapshot(at: 24))

        #expect(sustained.powerDeliveryState == .sustainedShortfall)
        #expect(firstUnknown.powerDeliveryState == .sustainedShortfall)
        #expect(persistentUnknown.powerDeliveryState == .unknown)
    }

    @Test
    func resumedDischargeDoesNotRestartGraceAfterOneUnknownSample() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(assistSnapshot(at: 0))
        _ = tracker.resolve(assistSnapshot(at: 10))
        _ = tracker.resolve(assistSnapshot(at: 15))
        let unknown = tracker.resolve(conflictedSnapshot(at: 18))
        let resumed = tracker.resolve(assistSnapshot(at: 21))

        #expect(unknown.powerDeliveryState == .sustainedShortfall)
        #expect(resumed.powerDeliveryState == .sustainedShortfall)
    }

    @Test
    func unknownFlowDoesNotCountTowardCalmRecovery() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(assistSnapshot(at: 0))
        _ = tracker.resolve(assistSnapshot(at: 10))
        _ = tracker.resolve(assistSnapshot(at: 15))
        _ = tracker.resolve(conflictedSnapshot(at: 18))
        let firstCalmSnapshot = calmSnapshot(at: 24)
        let firstCalm = tracker.resolve(firstCalmSnapshot)
        let recovered = tracker.resolve(calmSnapshot(at: 30))
        let firstCalmDiagnostics = firstCalmSnapshot.diagnostics(
            resolvedState: firstCalm
        )

        #expect(firstCalm.powerDeliveryState == .sustainedShortfall)
        #expect(firstCalm.confirmedShortfall?.deficitW == 18)
        #expect(
            firstCalmSnapshot.statusSubheadline(
                resolvedState: firstCalm
            ) == L10n.tr(
                "status.subheadline.inputVsLoad",
                Formatters.power(20),
                Formatters.power(38)
            )
        )
        #expect(
            firstCalmDiagnostics.contains {
                $0.title
                    == L10n.text("diag.powerDeliveryShortfall.title")
            }
        )
        #expect(
            firstCalmSnapshot.menuBarSymbolName(
                using: firstCalmDiagnostics,
                externalPowerState: firstCalm.externalPowerState
            ) == "exclamationmark.triangle.fill"
        )
        #expect(recovered.powerDeliveryState == .normal)
        #expect(recovered.confirmedShortfall == nil)
    }

    @Test
    func sustainedDischargeNeedsCorroboratingDeliveryEvidence() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(uncorroboratedAssistSnapshot(at: 0))
        _ = tracker.resolve(uncorroboratedAssistSnapshot(at: 10))
        let resolved = tracker.resolve(uncorroboratedAssistSnapshot(at: 15))

        #expect(resolved.batteryFlowEvidence == .discharging)
        #expect(resolved.powerDeliveryState == .unknown)
        #expect(resolved.powerDeliveryState != .sustainedShortfall)
    }

    @Test
    func oneCorroboratingSampleDoesNotConfirmAnOldAssistTimer() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(uncorroboratedAssistSnapshot(at: 0))
        _ = tracker.resolve(uncorroboratedAssistSnapshot(at: 10))
        let boundary = tracker.resolve(assistSnapshot(at: 15))
        let beforeConfirmation = tracker.resolve(assistSnapshot(at: 20))
        let confirmed = tracker.resolve(assistSnapshot(at: 21))

        #expect(boundary.powerDeliveryState == .unknown)
        #expect(beforeConfirmation.powerDeliveryState == .unknown)
        #expect(confirmed.powerDeliveryState == .sustainedShortfall)
    }

    @Test
    func smallBatteryDriftDoesNotPrearmARealAssistTimer() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(smallDriftSnapshot(at: 0))
        let holding = tracker.resolve(smallDriftSnapshot(at: 12))
        let prolongedDrift = tracker.resolve(smallDriftSnapshot(at: 15))
        let firstMaterialAssist = tracker.resolve(assistSnapshot(at: 18))

        #expect(holding.batteryFlowEvidence == .discharging)
        #expect(
            holding.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(holding.externalPowerState == .holding)
        #expect(prolongedDrift.powerDeliveryState == .normal)
        #expect(
            prolongedDrift.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(prolongedDrift.externalPowerState == .holding)
        #expect(
            firstMaterialAssist.powerDeliveryState
                == .transientBatteryAssist
        )
        #expect(
            firstMaterialAssist.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
    }

    @Test
    func repeatedIdenticalTimestampsDoNotConfirmHold() {
        var tracker = PowerStateTracker(configuration: configuration)
        var resolved: ResolvedPowerState?

        for _ in 0..<10 {
            resolved = tracker.resolve(calmSnapshot(at: 0))
        }

        #expect(
            resolved?.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(resolved?.externalPowerState == .connected)
    }

    @Test
    func sparseObservationGapDoesNotConfirmTemporalEvidence() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        let afterSparseGap = tracker.resolve(calmSnapshot(at: 20))

        #expect(
            afterSparseGap.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(afterSparseGap.externalPowerState == .connected)
    }

    @Test
    func interactiveAndBackgroundCadencesReachTheSameTimedHold() {
        var interactive = PowerStateTracker(configuration: configuration)
        var background = PowerStateTracker(configuration: configuration)
        var interactiveState: ResolvedPowerState?
        var backgroundState: ResolvedPowerState?

        for timestamp in stride(from: 0.0, through: 18.0, by: 3.0) {
            interactiveState = interactive.resolve(
                calmSnapshot(at: timestamp)
            )
        }
        interactiveState = interactive.resolve(calmSnapshot(at: 20))

        for timestamp in [0.0, 10.0, 20.0] {
            backgroundState = background.resolve(
                calmSnapshot(at: timestamp)
            )
        }

        #expect(interactiveState?.externalPowerState == .holding)
        #expect(backgroundState?.externalPowerState == .holding)
        #expect(
            interactiveState?.managedChargingState
                == backgroundState?.managedChargingState
        )
    }

    @Test
    func longObservationGapAndTargetChangeResetEvidence() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        let holding = tracker.resolve(calmSnapshot(at: 12))
        let afterGap = tracker.resolve(calmSnapshot(at: 40))
        let afterTargetChange = tracker.resolve(
            calmSnapshot(
                at: 43,
                batteryLevel: 90,
                policy: .manualLimit(targetPercent: 90)
            )
        )

        #expect(holding.externalPowerState == .holding)
        #expect(afterGap.externalPowerState == .connected)
        #expect(
            afterTargetChange.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
    }

    @Test
    func unavailablePolicyGraceIsBounded() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        _ = tracker.resolve(calmSnapshot(at: 12))
        let withinGrace = tracker.resolve(
            calmSnapshot(at: 15, policy: .unavailable)
        )
        _ = tracker.resolve(
            calmSnapshot(at: 25, policy: .unavailable)
        )
        let expired = tracker.resolve(
            calmSnapshot(at: 31, policy: .unavailable)
        )

        #expect(
            withinGrace.managedChargingState
                == .holdingAtLimit(targetPercent: 80)
        )
        #expect(expired.managedChargingState == nil)
    }

    @Test
    func unavailablePolicyIsNotReusedAcrossALongObservationGap() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        _ = tracker.resolve(calmSnapshot(at: 12))

        let afterGap = tracker.resolve(
            calmSnapshot(at: 40, policy: .unavailable)
        )

        #expect(afterGap.managedChargingState == nil)
        #expect(afterGap.externalPowerState == .connected)
    }

    @Test
    func disconnectClearsManagedStateImmediately() {
        var tracker = PowerStateTracker(configuration: configuration)
        _ = tracker.resolve(calmSnapshot(at: 0))
        _ = tracker.resolve(calmSnapshot(at: 12))
        let disconnected = tracker.resolve(
            makeTelemetrySnapshot(
                timestamp: date(15),
                powerSource: .battery,
                externalConnected: false,
                timeToEmptyMinutes: 120,
                batteryCurrentA: -1,
                batteryPowerW: 10,
                adapterInputPowerW: 0,
                systemLoadW: 10,
                adapterMaxPowerW: nil,
                chargingPolicyStatus: .manualLimit(targetPercent: 80)
            )
        )

        #expect(disconnected.managedChargingState == nil)
        #expect(disconnected.externalPowerState == .onBattery)
    }

    private func calmSnapshot(
        at seconds: TimeInterval,
        batteryLevel: Double = 80,
        policy: ObservedChargingPolicyStatus = .manualLimit(
            targetPercent: 80
        )
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: batteryLevel,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 20,
            systemLoadW: 20,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: policy
        )
    }

    private func reductionSnapshot(
        at seconds: TimeInterval,
        isCharging: Bool = false,
        batteryLevel: Double,
        policy: ObservedChargingPolicyStatus = .manualLimit(targetPercent: 80)
    ) -> TelemetrySnapshot {
        assistSnapshot(at: seconds, isCharging: isCharging, batteryLevel: batteryLevel, policy: policy, input: 0.1)
    }

    private func assistSnapshot(
        at seconds: TimeInterval,
        isCharging: Bool = false,
        batteryLevel: Double = 80,
        policy: ObservedChargingPolicyStatus = .manualLimit(targetPercent: 80),
        input: Double = 20
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: batteryLevel,
            isCharging: isCharging,
            batteryCurrentA: -1.5,
            batteryPowerW: 18,
            adapterInputPowerW: input,
            systemLoadW: input + 18,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: policy
        )
    }

    private func chargingSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 80,
            isCharging: true,
            batteryCurrentA: 1,
            batteryPowerW: -12,
            adapterInputPowerW: 32,
            systemLoadW: 20,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    private func chargingAboveLimitSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 99,
            isCharging: true,
            batteryCurrentA: 0.74,
            batteryPowerW: -9.4,
            adapterInputPowerW: 20.5,
            systemLoadW: 10.4,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    private func calmAboveLimitSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 100,
            isCharged: true,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 10.4,
            systemLoadW: 10.4,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    private func conflictedSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 80,
            isCharging: true,
            batteryCurrentA: 1,
            batteryPowerW: 18,
            adapterInputPowerW: 20,
            systemLoadW: 38,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    private func uncorroboratedAssistSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 80,
            batteryCurrentA: -1.5,
            batteryPowerW: 18,
            adapterInputPowerW: 38,
            systemLoadW: 38,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    private func modestShortfallSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 80,
            batteryCurrentA: -0.5,
            batteryPowerW: 5,
            adapterInputPowerW: 20,
            systemLoadW: 23,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    private func smallDriftSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 80,
            batteryCurrentA: -0.04,
            batteryPowerW: 0.5,
            adapterInputPowerW: 20,
            systemLoadW: 20,
            adapterMaxPowerW: 96,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    /// Readings from a MacBook Pro on macOS 27.2.1 with a 90% limit, shortly
    /// after a 100 W charger was reconnected at 88%.
    private func optimizedDischargeSnapshot(
        at seconds: TimeInterval,
        policy: ObservedChargingPolicyStatus
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 86,
            batteryVoltageV: 12.41,
            batteryCurrentA: -0.656,
            batteryPowerW: 8.14,
            adapterInputPowerW: 0.13,
            systemLoadW: 8.27,
            adapterMaxPowerW: 100,
            chargingPolicyStatus: policy
        )
    }

    private func saturatedAssistSnapshot(
        at seconds: TimeInterval
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            timestamp: date(seconds),
            batteryLevel: 90,
            batteryCurrentA: -1.5,
            batteryPowerW: 20,
            adapterInputPowerW: 20,
            systemLoadW: 40,
            adapterMaxPowerW: 20,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
    }

    private func date(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }
}
