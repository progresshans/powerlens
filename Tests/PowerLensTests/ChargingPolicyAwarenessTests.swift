import Testing
@testable import PowerLens

struct ChargingPolicyAwarenessTests {
    @Test
    func arbitraryManualLimitExplainsReductionWithoutChangingPhysicalFlow() {
        let physicalSnapshot = managedDischargeSnapshot(
            batteryLevel: 92,
            policy: nil
        )
        let managedSnapshot = managedDischargeSnapshot(
            batteryLevel: 92,
            policy: .manualLimit(targetPercent: 87)
        )

        #expect(physicalSnapshot.externalPowerState == .connected)
        #expect(managedSnapshot.externalPowerState == .connected)
        #expect(
            managedSnapshot.managedChargingState
                == .reducingToLimit(targetPercent: 87)
        )
        #expect(
            managedSnapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.reducing",
                    Formatters.percent(87)
                )
        )
        #expect(
            managedSnapshot.statusSubheadline
                == L10n.text("status.subheadline.manualLimit.reducing")
        )
        #expect(managedSnapshot.shouldSuppressPowerDeliveryWarnings)

        let physicalFlow = PowerFlowPresentationModel(
            snapshot: physicalSnapshot
        )
        let managedFlow = PowerFlowPresentationModel(
            snapshot: managedSnapshot
        )

        #expect(managedFlow.state == physicalFlow.state)
        #expect(managedFlow.routes == physicalFlow.routes)
        #expect(managedFlow.state == .underpowered)
        #expect(managedFlow.routes.map(\.role) == [.input, .battery])
    }

    @Test(arguments: [80, 87, 93])
    func manualLimitReductionIncludesOnePercentAboveTarget(
        targetPercent: Int
    ) {
        let snapshot = managedDischargeSnapshot(
            batteryLevel: Double(targetPercent + 1),
            policy: .manualLimit(targetPercent: targetPercent)
        )

        #expect(
            snapshot.managedChargingState
                == .reducingToLimit(targetPercent: targetPercent)
        )
        #expect(snapshot.shouldSuppressPowerDeliveryWarnings)
    }

    @Test
    func arbitraryManualLimitIsUsedWhileCharging() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 72,
            isCharging: true,
            timeToFullMinutes: 35,
            batteryCurrentA: 1.4,
            batteryPowerW: -20,
            adapterInputPowerW: 30,
            systemLoadW: 10,
            chargingPolicyStatus: .manualLimit(targetPercent: 93)
        )

        #expect(
            snapshot.managedChargingState
                == .chargingToLimit(targetPercent: 93)
        )
        #expect(
            snapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.charging",
                    Formatters.percent(93)
                )
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)

        let flow = PowerFlowPresentationModel(snapshot: snapshot)
        #expect(flow.state == .charging)
        #expect(flow.routes.map(\.role) == [.input, .charge])
    }

    @Test
    func manualLimitChargingAllowsOnePercentUpperTelemetryTolerance() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 88,
            isCharging: true,
            timeToFullMinutes: 15,
            batteryCurrentA: 0.8,
            batteryPowerW: -9,
            adapterInputPowerW: 19,
            systemLoadW: 10,
            chargingPolicyStatus: .manualLimit(targetPercent: 87)
        )

        #expect(
            snapshot.managedChargingState
                == .chargingToLimit(targetPercent: 87)
        )
    }

    @Test
    func manualLimitHoldUsesTheSelectedTarget() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 85,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 11,
            systemLoadW: 11,
            chargingPolicyStatus: .manualLimit(targetPercent: 85)
        )

        #expect(
            snapshot.managedChargingState
                == .holdingAtLimit(targetPercent: 85)
        )
        #expect(
            snapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.holding",
                    Formatters.percent(85)
                )
        )
        #expect(snapshot.shouldSuppressPowerDeliveryWarnings)

        let flow = PowerFlowPresentationModel(snapshot: snapshot)
        #expect(flow.state == .holding)
        #expect(flow.routes.map(\.role) == [.input])
    }

    @Test
    func primaryManagedChargingStatusIsNotRepeatedInSummaryDiagnostics() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 80,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 11,
            systemLoadW: 11,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
        let diagnostics = snapshot.diagnostics

        #expect(diagnostics.map(\.kind) == [.managedCharging])
        #expect(
            snapshot.diagnosticsExcludingPrimaryStatus(
                diagnostics,
                resolvedState: nil
            ).isEmpty
        )
    }

    @Test
    func managedChargingDiagnosticRemainsWhenWarningOwnsTheHeadline() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 80,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 11,
            systemLoadW: 11,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )
        let resolvedState = ResolvedPowerState(
            batteryFlowEvidence: .calm,
            managedChargingState: .holdingAtLimit(targetPercent: 80),
            powerDeliveryState: .sustainedShortfall,
            externalPowerState: .connected,
            confirmedShortfall: nil,
            configuredLimitPercent: 80
        )
        let diagnostics = snapshot.diagnostics(
            resolvedState: resolvedState
        )
        let summaryDiagnostics = snapshot.diagnosticsExcludingPrimaryStatus(
            diagnostics,
            resolvedState: resolvedState
        )

        #expect(snapshot.statusHeadline(resolvedState: resolvedState) == L10n.text("status.adapterBatteryAssist"))
        #expect(summaryDiagnostics.contains { $0.kind == .managedCharging })
    }

    @Test
    func compatibleTelemetryCanStillIdentifyManualLimitHold() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 85,
            batteryCurrentA: nil,
            batteryPowerW: nil,
            adapterInputPowerW: nil,
            systemLoadW: nil,
            chargingPolicyStatus: .manualLimit(targetPercent: 85)
        )

        #expect(snapshot.externalPowerState == .connected)
        #expect(
            snapshot.managedChargingState
                == .holdingAtLimit(targetPercent: 85)
        )
        #expect(snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.holding",
                    Formatters.percent(85)
                )
        )

        let flow = PowerFlowPresentationModel(snapshot: snapshot)
        // The managed charging status remains known, while compatible mode
        // has no wattages from which to construct a balanced power diagram.
        #expect(flow.state == .unknown)
        #expect(flow.routes.map(\.role) == [.input])
        #expect(flow.connectionStyle == .hidden)
        #expect(flow.routes.first?.source.value == L10n.text("common.none"))
        #expect(flow.routes.first?.target.value == L10n.text("common.none"))
    }

    @Test
    func compatibleHoldFallbackRejectsConflictingEvidence() {
        let withDischargeEstimate = makeTelemetrySnapshot(
            batteryLevel: 85,
            timeToEmptyMinutes: 90,
            batteryCurrentA: nil,
            batteryPowerW: nil,
            adapterInputPowerW: nil,
            systemLoadW: nil,
            chargingPolicyStatus: .manualLimit(targetPercent: 85)
        )
        let withMeasuredBatteryFlow = makeTelemetrySnapshot(
            batteryLevel: 85,
            batteryCurrentA: nil,
            batteryPowerW: 5,
            adapterInputPowerW: nil,
            systemLoadW: nil,
            chargingPolicyStatus: .manualLimit(targetPercent: 85)
        )
        let withClearPowerDeficit = makeTelemetrySnapshot(
            batteryLevel: 85,
            batteryCurrentA: nil,
            batteryPowerW: nil,
            adapterInputPowerW: 10,
            systemLoadW: 16,
            chargingPolicyStatus: .manualLimit(targetPercent: 85)
        )

        for snapshot in [
            withDischargeEstimate,
            withMeasuredBatteryFlow,
            withClearPowerDeficit,
        ] {
            #expect(
                snapshot.managedChargingState
                    == .limitConfigured(targetPercent: 85)
            )
        }
    }

    @Test
    func manualLimitHoldUsesToleranceAndReportsLevelsBeyondIt() {
        let lowerBoundary = calmSnapshot(
            batteryLevel: 80,
            targetPercent: 85
        )
        let upperBoundary = calmSnapshot(
            batteryLevel: 86,
            targetPercent: 85
        )
        let belowRange = calmSnapshot(
            batteryLevel: 79,
            targetPercent: 85
        )
        let aboveRange = calmSnapshot(
            batteryLevel: 87,
            targetPercent: 85
        )

        #expect(
            lowerBoundary.managedChargingState
                == .holdingAtLimit(targetPercent: 85)
        )
        #expect(
            upperBoundary.managedChargingState
                == .holdingAtLimit(targetPercent: 85)
        )
        #expect(
            belowRange.managedChargingState
                == .limitConfigured(targetPercent: 85)
        )
        #expect(
            aboveRange.managedChargingState
                == .aboveConfiguredLimit(targetPercent: 85)
        )
    }

    @Test
    func hundredPercentLimitNeverClaimsReduction() {
        let snapshot = managedDischargeSnapshot(
            batteryLevel: 95,
            policy: .manualLimit(targetPercent: 100)
        )

        #expect(
            snapshot.managedChargingState
                == .limitConfigured(targetPercent: 100)
        )
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.adapterBatteryAssist")
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.managedChargingDiagnosticTitle
                == L10n.tr(
                    "status.manualLimit.active",
                    Formatters.percent(100)
                )
        )
    }

    @Test
    func dischargeBelowManualLimitRemainsAPhysicalPowerCondition() {
        let snapshot = managedDischargeSnapshot(
            batteryLevel: 70,
            policy: .manualLimit(targetPercent: 87)
        )

        #expect(
            snapshot.managedChargingState
                == .limitConfigured(targetPercent: 87)
        )
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.adapterBatteryAssist")
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.managedChargingDiagnosticTitle
                == L10n.tr(
                    "status.manualLimit.active",
                    Formatters.percent(87)
                )
        )
        #expect(
            PowerFlowPresentationModel(snapshot: snapshot).state == .underpowered
        )
    }

    @Test
    func chargingAboveManualLimitReportsObservedFlowWithoutTargetClaim() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 99,
            isCharging: true,
            timeToFullMinutes: 0,
            batteryCurrentA: 0.74,
            batteryPowerW: -9.4,
            adapterInputPowerW: 20.5,
            systemLoadW: 10.4,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )

        #expect(
            snapshot.managedChargingState
                == .chargingBeyondLimit(targetPercent: 80)
        )
        #expect(
            snapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.chargingBeyond",
                    Formatters.percent(80)
                )
        )
        #expect(
            snapshot.statusSubheadline
                == L10n.text(
                    "status.subheadline.manualLimit.chargingBeyond"
                )
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.managedChargingDiagnosticTitle
                == snapshot.statusHeadline
        )
        #expect(
            snapshot.managedChargingDiagnosticMessage
                == L10n.text(
                    "diag.manualLimit.chargingBeyond.message"
                )
        )

        let flow = PowerFlowPresentationModel(snapshot: snapshot)
        #expect(flow.state == .charging)
        #expect(flow.routes.map(\.role) == [.input, .charge])
    }

    @Test
    func measuredChargeDetectsLimitOverrideWhenSystemFlagLags() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 99,
            isCharging: false,
            batteryCurrentA: 0.74,
            batteryPowerW: -9.4,
            adapterInputPowerW: 20.5,
            systemLoadW: 10.4,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )

        #expect(snapshot.batteryFlowEvidence == .charging)
        #expect(
            snapshot.managedChargingState
                == .chargingBeyondLimit(targetPercent: 80)
        )
    }

    @Test
    func measuredDischargeRejectsStaleChargingFlagAboveLimit() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 99,
            isCharging: true,
            timeToFullMinutes: 10,
            batteryCurrentA: -0.74,
            batteryPowerW: 9.4,
            adapterInputPowerW: 0.1,
            systemLoadW: 9.5,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )

        #expect(snapshot.batteryFlowEvidence == .discharging)
        #expect(
            snapshot.managedChargingState
                == .reducingToLimit(targetPercent: 80)
        )
        #expect(
            snapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.reducing",
                    Formatters.percent(80)
                )
        )
    }

    @Test
    func hundredPercentLimitNeverClaimsATemporaryOverride() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 100,
            isCharging: true,
            batteryCurrentA: 0.5,
            batteryPowerW: -6,
            adapterInputPowerW: 16,
            systemLoadW: 10,
            chargingPolicyStatus: .manualLimit(targetPercent: 100)
        )

        #expect(
            snapshot.managedChargingState
                == .chargingToLimit(targetPercent: 100)
        )
    }

    @Test
    func fullBatteryAboveManualLimitKeepsAContextualExplanation() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 100,
            isCharging: false,
            isCharged: true,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 10.4,
            systemLoadW: 10.4,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )

        #expect(
            snapshot.managedChargingState
                == .aboveConfiguredLimit(targetPercent: 80)
        )
        #expect(
            snapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.above",
                    Formatters.percent(80)
                )
        )
        #expect(
            snapshot.statusSubheadline
                == L10n.text("status.subheadline.manualLimit.above")
        )
        #expect(
            snapshot.managedChargingState?
                .suppressesPowerDeliveryWarnings == false
        )
        #expect(
            snapshot.managedChargingDiagnosticTitle
                == snapshot.statusHeadline
        )
        #expect(
            snapshot.managedChargingDiagnosticMessage
                == L10n.text("diag.manualLimit.above.message")
        )
    }

    @Test
    func saturatedAdapterWarningCanCoexistWithManualLimit() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 90,
            batteryCurrentA: -1.6,
            batteryPowerW: 20,
            adapterInputPowerW: 20,
            systemLoadW: 40,
            adapterMaxPowerW: 20,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )

        #expect(snapshot.hasClearAdapterCapacityShortfall)
        #expect(
            snapshot.managedChargingState
                == .limitConfigured(targetPercent: 80)
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.adapterBatteryAssist")
        )
        #expect(
            PowerFlowPresentationModel(snapshot: snapshot).state == .underpowered
        )
    }

    @Test
    func workingAdapterBelowItsRatingStillAllowsWarningsAboveTheLimit() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 90,
            batteryCurrentA: -1.6,
            batteryPowerW: 10,
            adapterInputPowerW: 20,
            systemLoadW: 30,
            adapterMaxPowerW: 97,
            chargingPolicyStatus: .manualLimit(targetPercent: 80)
        )

        #expect(snapshot.hasLowInputRelativeToAdapterRating)
        #expect(!snapshot.hasClearAdapterCapacityShortfall)
        #expect(
            snapshot.managedChargingState
                == .aboveConfiguredLimit(targetPercent: 80)
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(snapshot.diagnostics.contains { $0.kind == .powerDeliveryShortfall })
        #expect(
            snapshot.statusHeadline
                == L10n.tr(
                    "status.manualLimit.above",
                    Formatters.percent(80)
                )
        )
    }

    @Test
    func disconnectedPowerTakesPriorityOverStalePolicy() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 70,
            powerSource: .battery,
            externalConnected: false,
            timeToEmptyMinutes: 180,
            batteryCurrentA: -0.8,
            batteryPowerW: 9,
            adapterInputPowerW: 0,
            systemLoadW: 9,
            adapterMaxPowerW: nil,
            chargingPolicyStatus: .manualLimit(targetPercent: 87)
        )

        #expect(snapshot.managedChargingState == nil)
        #expect(snapshot.externalPowerState == .onBattery)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.runningOnBattery")
        )

        let flow = PowerFlowPresentationModel(snapshot: snapshot)
        #expect(flow.state == .discharging)
        #expect(flow.routes.map(\.role) == [.battery])
    }

    @Test
    func optimizedChargingOverridesCopyOnlyWhilePhysicallyCharging() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 76,
            isCharging: true,
            timeToFullMinutes: 40,
            batteryCurrentA: 1,
            batteryPowerW: -12,
            adapterInputPowerW: 22,
            systemLoadW: 10,
            chargingPolicyStatus: .optimizedCharging
        )

        #expect(snapshot.managedChargingState == .optimizedCharging)
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.optimizedCharging.active")
        )
        #expect(
            PowerFlowPresentationModel(snapshot: snapshot).state == .charging
        )
    }

    @Test
    func optimizedChargingHoldExplainsCalmBattery() {
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 80,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 11,
            systemLoadW: 11,
            chargingPolicyStatus: .optimizedCharging
        )

        #expect(snapshot.managedChargingState == .optimizedHold)
        #expect(snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.optimizedCharging.holding")
        )

        let flow = PowerFlowPresentationModel(snapshot: snapshot)
        #expect(flow.state == .holding)
        #expect(flow.routes.map(\.role) == [.input])
    }

    @Test
    func optimizedPolicyShowsManagedStateWithoutAssigningDischargeCause() {
        let snapshot = managedDischargeSnapshot(
            batteryLevel: 76,
            policy: .optimizedCharging
        )

        #expect(snapshot.managedChargingState == .optimizedActive)
        #expect(snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.optimizedCharging.active")
        )
        #expect(
            snapshot.statusSubheadline
                == L10n.text(
                    "status.subheadline.optimizedCharging.activeFlowUnknown"
                )
        )
        #expect(
            snapshot.managedChargingDiagnosticTitle
                == L10n.text("status.optimizedCharging.active")
        )
        #expect(
            PowerFlowPresentationModel(snapshot: snapshot).state == .underpowered
        )
    }

    @Test
    func optimizedChargingBelowLimitExplainsRunningFromBattery() {
        let snapshot = optimizedDischargeSnapshot(
            policy: .manualLimit(
                targetPercent: 90,
                optimizedChargingEngaged: true
            )
        )

        #expect(snapshot.isRunningFromBatteryWithIdleAdapter)
        #expect(snapshot.hasCorroboratedPowerDeliveryShortfall)
        #expect(
            snapshot.managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )
        #expect(snapshot.managedChargingState?.targetPercent == 90)
        #expect(snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.optimizedCharging.discharging")
        )
        #expect(
            snapshot.statusSubheadline
                == L10n.tr(
                    "status.subheadline.optimizedCharging.discharging",
                    Formatters.percent(90)
                )
        )
        #expect(
            !snapshot.diagnostics.contains {
                $0.kind == .powerDeliveryShortfall
            }
        )

        // The explanation never changes the measured flow.
        let flow = PowerFlowPresentationModel(snapshot: snapshot)
        let physicalFlow = PowerFlowPresentationModel(
            snapshot: optimizedDischargeSnapshot(policy: nil)
        )
        #expect(flow.state == physicalFlow.state)
        #expect(flow.routes == physicalFlow.routes)
    }

    @Test
    func limitAloneDoesNotExplainRunningFromBatteryBelowIt() {
        let snapshot = optimizedDischargeSnapshot(
            policy: .manualLimit(targetPercent: 90)
        )

        #expect(
            snapshot.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.adapterBatteryAssist")
        )
    }

    @Test
    func optimizedChargingDoesNotExplainABatteryBelowItsHoldLevel() {
        let engaged = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )

        // Optimized Battery Charging only delays charging past 80%, with a
        // point of tolerance.
        #expect(
            optimizedDischargeSnapshot(batteryLevel: 79, policy: engaged)
                .managedChargingState
                == .optimizedDischarging(limitPercent: 90)
        )
        // Lower down, a battery carrying the Mac while the charger sits idle
        // is a delivery problem, not a charging schedule.
        let low = optimizedDischargeSnapshot(batteryLevel: 40, policy: engaged)
        #expect(low.managedChargingState == .limitConfigured(targetPercent: 90))
        #expect(!low.shouldSuppressPowerDeliveryWarnings)
        #expect(
            optimizedDischargeSnapshot(batteryLevel: 78.9, policy: engaged)
                .managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
    }

    @Test
    func unknownOptimizedChargingKeepsTheLimitBehaviour() {
        let unknown = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: nil
        )

        // Below the limit nothing explains the discharge, so the warning stays.
        let below = optimizedDischargeSnapshot(policy: unknown)
        #expect(below.managedChargingState == .limitConfigured(targetPercent: 90))
        #expect(!below.shouldSuppressPowerDeliveryWarnings)

        // Above it, the limit still explains the reduction, as before the
        // optimized charging query existed.
        let above = optimizedDischargeSnapshot(batteryLevel: 93, policy: unknown)
        #expect(above.managedChargingState == .reducingToLimit(targetPercent: 90))
        #expect(above.shouldSuppressPowerDeliveryWarnings)
    }

    @Test
    func optimizedChargingDoesNotExcuseAChargerThatCannotKeepUp() {
        // The charger delivers what it can, so macOS is drawing from it.
        let snapshot = makeTelemetrySnapshot(
            batteryLevel: 86,
            batteryVoltageV: 12.4,
            batteryCurrentA: -1.6,
            batteryPowerW: 20,
            adapterInputPowerW: 20,
            systemLoadW: 40,
            adapterMaxPowerW: 100,
            chargingPolicyStatus: .manualLimit(
                targetPercent: 90,
                optimizedChargingEngaged: true
            )
        )

        #expect(!snapshot.isRunningFromBatteryWithIdleAdapter)
        #expect(
            snapshot.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
        #expect(!snapshot.shouldSuppressPowerDeliveryWarnings)
        #expect(
            snapshot.statusHeadline
                == L10n.text("status.adapterBatteryAssist")
        )
    }

    @Test
    func unmeasuredAdapterInputCannotShowAnIdleAdapter() {
        let snapshot = optimizedDischargeSnapshot(
            adapterInputPowerW: nil,
            policy: .manualLimit(
                targetPercent: 90,
                optimizedChargingEngaged: true
            )
        )

        #expect(!snapshot.isRunningFromBatteryWithIdleAdapter)
        #expect(
            snapshot.managedChargingState
                == .limitConfigured(targetPercent: 90)
        )
    }

    @Test
    func optimizedChargingKeepsExistingLimitStatesAwayFromIdleDischarge() {
        let engaged = ObservedChargingPolicyStatus.manualLimit(
            targetPercent: 90,
            optimizedChargingEngaged: true
        )

        // Above the limit, the limit itself explains the discharge.
        #expect(
            optimizedDischargeSnapshot(batteryLevel: 93, policy: engaged)
                .managedChargingState
                == .reducingToLimit(targetPercent: 90)
        )
        // A resting battery at the limit is a hold.
        #expect(
            makeTelemetrySnapshot(
                batteryLevel: 90,
                batteryCurrentA: 0,
                batteryPowerW: 0,
                adapterInputPowerW: 0.8,
                systemLoadW: 0.8,
                adapterMaxPowerW: 100,
                chargingPolicyStatus: engaged
            ).managedChargingState
                == .holdingAtLimit(targetPercent: 90)
        )
        // Charging toward the limit stays a charging state.
        #expect(
            makeTelemetrySnapshot(
                batteryLevel: 84,
                isCharging: true,
                batteryCurrentA: 2.6,
                batteryPowerW: -32.8,
                adapterInputPowerW: 39.2,
                systemLoadW: 6.3,
                adapterMaxPowerW: 100,
                chargingPolicyStatus: engaged
            ).managedChargingState
                == .chargingToLimit(targetPercent: 90)
        )
    }

    @Test
    func invalidRuntimeManualLimitsAreIgnored() {
        let zero = calmSnapshot(batteryLevel: 80, targetPercent: 0)
        let overHundred = calmSnapshot(
            batteryLevel: 80,
            targetPercent: 101
        )

        #expect(zero.managedChargingState == nil)
        #expect(overHundred.managedChargingState == nil)
    }

    private func managedDischargeSnapshot(
        batteryLevel: Double,
        policy: ObservedChargingPolicyStatus?
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            batteryLevel: batteryLevel,
            timeToEmptyMinutes: 120,
            batteryCurrentA: -1.2,
            batteryPowerW: 14.8,
            adapterInputPowerW: 0.2,
            systemLoadW: 15,
            chargingPolicyStatus: policy
        )
    }

    /// Readings from a MacBook Pro on macOS 27.2.1 with a 90% limit, shortly
    /// after a 100 W charger was reconnected at 88%: the charger held a 20 V
    /// contract while the Mac drew about 0.1 W from it.
    private func optimizedDischargeSnapshot(
        batteryLevel: Double = 86,
        adapterInputPowerW: Double? = 0.13,
        policy: ObservedChargingPolicyStatus?
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            batteryLevel: batteryLevel,
            batteryVoltageV: 12.41,
            batteryCurrentA: -0.656,
            batteryPowerW: 8.14,
            adapterInputPowerW: adapterInputPowerW,
            systemLoadW: 8.27,
            adapterMaxPowerW: 100,
            chargingPolicyStatus: policy
        )
    }

    private func calmSnapshot(
        batteryLevel: Double,
        targetPercent: Int
    ) -> TelemetrySnapshot {
        makeTelemetrySnapshot(
            batteryLevel: batteryLevel,
            batteryCurrentA: 0,
            batteryPowerW: 0,
            adapterInputPowerW: 11,
            systemLoadW: 11,
            chargingPolicyStatus: .manualLimit(
                targetPercent: targetPercent
            )
        )
    }
}
