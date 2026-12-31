import Foundation

enum PowerDeliveryState: Equatable, Sendable {
    case normal
    case transientBatteryAssist
    case sustainedShortfall
    case unknown
}

struct ConfirmedPowerDeliveryShortfall: Equatable, Sendable {
    let deficitW: Double
    let adapterInputPowerW: Double
    let systemLoadW: Double
    /// Retain just the aggregate from this observation. A later port reading
    /// cannot explain the warning held during recovery.
    let usbOutput: USBOutput?

    init?(snapshot: TelemetrySnapshot) {
        guard snapshot.hasCorroboratedPowerDeliveryShortfall,
              let deficitW = snapshot.estimatedPowerDeficitW,
              let adapterInputPowerW = snapshot.adapterInputPowerW,
              let systemLoadW = snapshot.systemLoadW else {
            return nil
        }

        self.deficitW = deficitW
        self.adapterInputPowerW = adapterInputPowerW
        self.systemLoadW = systemLoadW

        usbOutput = USBOutput(snapshot: snapshot, deficitW: deficitW)
    }

    /// USB output can be up to a minute old. It can inform advice, never
    /// establish a cause or change the shortfall threshold, confirmation or
    /// recovery timing.
    struct USBOutput: Equatable, Sendable {
        let watts: Double
        let isLowerBound: Bool
        let suggestsSeparatePower: Bool

        init?(snapshot: TelemetrySnapshot, deficitW: Double) {
            guard let coverage = snapshot.usbPowerCoverage, coverage != .scanFailed,
                  let outputMW = snapshot.knownUSBOutputMW, outputMW > 0,
                  let rawInput = snapshot.adapterInputPowerW, let total = snapshot.systemLoadW,
                  let deficitMW = Int(exactly: (deficitW * 1_000).rounded()) else { return nil }
            let flow = PowerFlowReadings(snapshot: snapshot)
            guard flow.state == .underpowered, flow.systemPowerSource == .measured,
                  let split = flow.deviceSplit, let input = flow.inputPower else { return nil }

            // Rounding a lower bound up would overstate the known output.
            isLowerBound = coverage == .partial
            watts = isLowerBound ? Double(outputMW / 100) / 10 : split.devices.watts
            guard watts > 0 else { return nil }

            // The warning prints input and load separately, which can
            // produce a different gap than the badge.
            let ticks = PowerFlowReadings.ticks
            let printedGap = ticks(total) - ticks(rawInput)
            suggestsSeparatePower = flow.hasTwoSupplies && flow.inputAdjustment == nil
                && !snapshot.isRunningFromBatteryWithIdleAdapter
                && outputMW > deficitMW && ticks(watts) > max(printedGap, ticks(deficitW))
                && split.mac.watts < input.watts
        }
    }
}

struct ResolvedPowerState: Equatable, Sendable {
    let batteryFlowEvidence: BatteryFlowEvidence
    let managedChargingState: ManagedChargingState?
    let powerDeliveryState: PowerDeliveryState
    let externalPowerState: ExternalPowerState
    let confirmedShortfall: ConfirmedPowerDeliveryShortfall?
    /// The selected limit can differ from the current action's target.
    let configuredLimitPercent: Int?

    var shouldSuppressPowerDeliveryWarnings: Bool {
        powerDeliveryState != .sustainedShortfall
    }
}

struct PowerStateHysteresisConfiguration: Equatable, Sendable {
    let holdConfirmation: TimeInterval
    let transientAssistGrace: TimeInterval
    let shortfallEvidenceConfirmation: TimeInterval
    let reductionConfirmation: TimeInterval
    let recoveryConfirmation: TimeInterval
    let unavailablePolicyGrace: TimeInterval
    let maximumObservationGap: TimeInterval

    init(
        holdConfirmation: TimeInterval = 12,
        transientAssistGrace: TimeInterval = 15,
        shortfallEvidenceConfirmation: TimeInterval = 6,
        reductionConfirmation: TimeInterval = 15,
        recoveryConfirmation: TimeInterval = 6,
        unavailablePolicyGrace: TimeInterval = 15,
        maximumObservationGap: TimeInterval = 20
    ) {
        self.holdConfirmation = max(holdConfirmation, 0)
        self.transientAssistGrace = max(transientAssistGrace, 0)
        self.shortfallEvidenceConfirmation = max(
            shortfallEvidenceConfirmation,
            0
        )
        self.reductionConfirmation = max(reductionConfirmation, 0)
        self.recoveryConfirmation = max(recoveryConfirmation, 0)
        self.unavailablePolicyGrace = max(unavailablePolicyGrace, 0)
        self.maximumObservationGap = max(maximumObservationGap, 0)
    }
}

/// Stabilizes causal charging explanations without delaying the latest physical
/// power-flow diagram.
///
/// The tracker consumes snapshot timestamps rather than sample counts so manual
/// refreshes and the 3-second/10-second refresh cadences share the same rules.
struct PowerStateTracker: Sendable {
    private enum PolicyIdentity: Equatable, Sendable {
        case manualLimit(Int)
        case optimizedCharging
        case inactive
    }

    private let configuration: PowerStateHysteresisConfiguration
    private var lastTimestamp: Date?
    private var lastExternalConnected: Bool?
    private var lastAvailablePolicy: ObservedChargingPolicyStatus?
    private var unavailableSince: Date?
    /// When the answer to whether Optimized Battery Charging is engaged was
    /// first lost, by either kind of read failure.
    private var optimizedChargingUnknownSince: Date?
    private var policyIdentity: PolicyIdentity?
    private var lastDecision: ChargingDecision?
    private var decisionMissingSince: Date?
    private var stableManagedState: ManagedChargingState?
    private struct ManagedCandidate {
        let state: ManagedChargingState?
        let confirmingCharge: Bool
        let since: Date
    }
    private var managedCandidate: ManagedCandidate?
    private var physicalHoldSince: Date?
    private var assistSince: Date?
    private var shortfallEvidenceSince: Date?
    private var recoverySince: Date?
    private var uncertainSince: Date?
    private var deliveryState: PowerDeliveryState = .normal
    private var confirmedShortfall: ConfirmedPowerDeliveryShortfall?

    init(
        configuration: PowerStateHysteresisConfiguration = .init()
    ) {
        self.configuration = configuration
    }

    mutating func reset() {
        lastTimestamp = nil
        lastExternalConnected = nil
        lastAvailablePolicy = nil
        lastDecision = nil
        decisionMissingSince = nil
        unavailableSince = nil
        optimizedChargingUnknownSince = nil
        policyIdentity = nil
        stableManagedState = nil
        managedCandidate = nil
        physicalHoldSince = nil
        assistSince = nil
        shortfallEvidenceSince = nil
        recoverySince = nil
        uncertainSince = nil
        deliveryState = .normal
        confirmedShortfall = nil
    }

    mutating func resolve(
        _ snapshot: TelemetrySnapshot
    ) -> ResolvedPowerState {
        // Keep the limit through brief policy failures on either source,
        // without carrying charging decisions across a disconnect.
        if let lastExternalConnected, lastExternalConnected != snapshot.externalConnected { reset() }
        lastExternalConnected = snapshot.externalConnected
        let timestamp = prepareForObservation(at: snapshot.timestamp)
        let effectivePolicy = resolveEffectivePolicy(snapshot.chargingPolicyStatus, at: timestamp)
        guard snapshot.externalConnected else {
            lastTimestamp = timestamp
            return ResolvedPowerState(
                batteryFlowEvidence: snapshot.batteryFlowEvidence,
                managedChargingState: nil,
                powerDeliveryState: .normal,
                externalPowerState: .onBattery,
                confirmedShortfall: nil,
                configuredLimitPercent: effectivePolicy?.targetPercent
            )
        }

        updatePolicyIdentity(
            for: effectivePolicy,
            at: timestamp
        )

        let decision = effectiveDecision(snapshot.chargingDecision, at: timestamp)
        let policySnapshot = snapshot.withChargingPolicyStatus(effectivePolicy, decision: decision)
        let flow = policySnapshot.batteryFlowEvidence
        let instantaneousManagedState =
            policySnapshot.managedChargingState

        // Stabilize the policy explanation before evaluating delivery. This
        // keeps `updateDeliveryState` as the single owner of delivery-state
        // transitions, including both confirmation and recovery hysteresis.
        if let decision {
            updateReportedState(
                candidate: instantaneousManagedState,
                action: decision.state,
                snapshot: policySnapshot,
                flow: flow,
                at: timestamp
            )
        } else {
            switch stableManagedState {
            case .reported, .chargedToFull: stableManagedState = nil
            default: break
            }
            updateManagedState(
                candidate: instantaneousManagedState,
                effectivePolicy: effectivePolicy,
                at: timestamp
            )
        }
        let managedDischargeContext = isManagedDischargeContext(
            snapshot: policySnapshot,
            instantaneousState: instantaneousManagedState
        )
        updateDeliveryState(
            snapshot: policySnapshot,
            flow: flow,
            managedDischargeContext: managedDischargeContext,
            at: timestamp
        )

        if stableManagedState?.isHolding == true,
           deliveryState == .sustainedShortfall {
            stableManagedState = fallbackManagedState(for: effectivePolicy)
            managedCandidate = nil
        }

        let externalPowerState = resolveExternalPowerState(
            snapshot: policySnapshot,
            flow: flow,
            at: timestamp
        )
        lastTimestamp = timestamp

        return ResolvedPowerState(
            batteryFlowEvidence: flow,
            managedChargingState: stableManagedState
                ?? (decision == nil ? fallbackManagedState(for: effectivePolicy) : nil),
            powerDeliveryState: deliveryState,
            externalPowerState: externalPowerState,
            confirmedShortfall: confirmedShortfall,
            configuredLimitPercent: effectivePolicy?.targetPercent
        )
    }

    private mutating func prepareForObservation(at timestamp: Date) -> Date {
        guard let lastTimestamp else {
            return timestamp
        }

        let gap = timestamp.timeIntervalSince(lastTimestamp)
        if gap <= 0 {
            return lastTimestamp
        }
        if gap >= configuration.maximumObservationGap {
            resetTemporalEvidence()
        }
        return timestamp
    }

    /// The charging policy to explain this sample with. Short read failures
    /// keep the last readable answers for `unavailablePolicyGrace`:
    ///
    /// - When nothing could be read, the whole policy holds, timed from that
    ///   failure.
    /// - When the limit was read without whether Optimized Battery Charging
    ///   is engaged, the last answer for the same limit holds.
    ///
    /// That answer has one clock for both kinds of failure, started by the
    /// first failure that lost it, so failures that alternate between the
    /// two kinds cannot stretch it. Internal so tests can follow each step.
    mutating func resolveEffectivePolicy(
        _ observedPolicy: ObservedChargingPolicyStatus?,
        at timestamp: Date
    ) -> ObservedChargingPolicyStatus? {
        guard let observedPolicy else {
            lastAvailablePolicy = nil
            unavailableSince = nil
            optimizedChargingUnknownSince = nil
            return nil
        }

        switch observedPolicy {
        case let .manualLimit(targetPercent, nil):
            // One failed query must not flash the shortfall caution or
            // restart a confirmation.
            unavailableSince = nil
            markOptimizedChargingUnknown(at: timestamp)
            if case let .manualLimit(lastTarget, _?)? = lastAvailablePolicy,
               lastTarget == targetPercent {
                return withinOptimizedChargingGrace(
                    lastAvailablePolicy,
                    at: timestamp
                )
            }
            lastAvailablePolicy = observedPolicy
            return observedPolicy
        case .manualLimit, .optimizedCharging, .inactive:
            lastAvailablePolicy = observedPolicy
            unavailableSince = nil
            optimizedChargingUnknownSince = nil
            return observedPolicy
        case .unavailable:
            if unavailableSince == nil {
                unavailableSince = timestamp
            }
            markOptimizedChargingUnknown(at: timestamp)
            guard let unavailableSince,
                  elapsed(from: unavailableSince, to: timestamp)
                    <= configuration.unavailablePolicyGrace else {
                lastAvailablePolicy = nil
                return nil
            }
            return withinOptimizedChargingGrace(
                lastAvailablePolicy,
                at: timestamp
            )
        }
    }

    private mutating func markOptimizedChargingUnknown(at timestamp: Date) {
        if optimizedChargingUnknownSince == nil {
            optimizedChargingUnknownSince = timestamp
        }
    }

    /// The policy as it was, or the same limit without its optimized
    /// charging answer once that answer has been missing for longer than
    /// the grace.
    private func withinOptimizedChargingGrace(
        _ policy: ObservedChargingPolicyStatus?,
        at timestamp: Date
    ) -> ObservedChargingPolicyStatus? {
        guard case let .manualLimit(targetPercent, _?)? = policy,
              let optimizedChargingUnknownSince,
              elapsed(from: optimizedChargingUnknownSince, to: timestamp)
                > configuration.unavailablePolicyGrace else {
            return policy
        }
        return .manualLimit(
            targetPercent: targetPercent,
            optimizedChargingEngaged: nil
        )
    }

    /// Only a failed read can borrow the previous answer. A new name, even
    /// one we do not understand, always replaces it immediately.
    private mutating func effectiveDecision(
        _ decision: ChargingDecision?, at timestamp: Date
    ) -> ChargingDecision? {
        if let decision {
            lastDecision = decision.state.isRecognized ? decision : nil
            decisionMissingSince = nil
            return lastDecision
        }
        guard let previous = lastDecision else { return nil }
        let since = decisionMissingSince ?? timestamp
        decisionMissingSince = since
        guard elapsed(from: since, to: timestamp) <= configuration.unavailablePolicyGrace else {
            lastDecision = nil
            decisionMissingSince = nil
            return nil
        }
        return previous
    }

    private mutating func updatePolicyIdentity(
        for policy: ObservedChargingPolicyStatus?,
        at timestamp: Date
    ) {
        let newIdentity = identity(for: policy)
        guard newIdentity != policyIdentity else {
            return
        }

        policyIdentity = newIdentity
        lastDecision = nil
        decisionMissingSince = nil
        stableManagedState = nil
        managedCandidate = nil
        physicalHoldSince = nil
        assistSince = nil
        shortfallEvidenceSince = nil
        recoverySince = nil
        uncertainSince = nil
        deliveryState = .normal
        confirmedShortfall = nil

        if newIdentity == .inactive || newIdentity == nil {
            unavailableSince = policy == .unavailable ? timestamp : nil
        }
    }

    private func identity(
        for policy: ObservedChargingPolicyStatus?
    ) -> PolicyIdentity? {
        switch policy {
        case let .manualLimit(targetPercent, _):
            // Optimized charging engaging under the same limit is a new
            // explanation, not a new policy: the managed-state hysteresis
            // handles it without discarding delivery evidence.
            guard (1...100).contains(targetPercent) else {
                return nil
            }
            return .manualLimit(targetPercent)
        case .optimizedCharging:
            return .optimizedCharging
        case .inactive:
            return .inactive
        case .unavailable, nil:
            return nil
        }
    }

    private mutating func updateDeliveryState(
        snapshot: TelemetrySnapshot,
        flow: BatteryFlowEvidence,
        managedDischargeContext: Bool,
        at timestamp: Date
    ) {
        let batteryIsMateriallyAssisting =
            snapshot.hasMaterialBatteryAssist
        if (
            flow == .conflicted
                || flow == .unavailable
        ) && !batteryIsMateriallyAssisting {
            recoverySince = nil
            if deliveryState == .sustainedShortfall {
                if uncertainSince == nil {
                    uncertainSince = timestamp
                }
                if let uncertainSince,
                   elapsed(from: uncertainSince, to: timestamp)
                       >= configuration.recoveryConfirmation {
                    deliveryState = .unknown
                    assistSince = nil
                    shortfallEvidenceSince = nil
                    self.uncertainSince = nil
                    confirmedShortfall = nil
                }
                return
            }

            assistSince = nil
            shortfallEvidenceSince = nil
            uncertainSince = nil
            deliveryState = .unknown
            confirmedShortfall = nil
            return
        }

        if batteryIsMateriallyAssisting && !managedDischargeContext {
            recoverySince = nil
            if assistSince == nil {
                assistSince = timestamp
                shortfallEvidenceSince = nil
            }

            let corroboratesShortfall =
                snapshot.hasCorroboratedPowerDeliveryShortfall
            if corroboratesShortfall {
                if shortfallEvidenceSince == nil {
                    shortfallEvidenceSince = timestamp
                }
            } else if deliveryState != .sustainedShortfall {
                shortfallEvidenceSince = nil
            }

            if deliveryState == .sustainedShortfall {
                if corroboratesShortfall {
                    uncertainSince = nil
                    confirmedShortfall = ConfirmedPowerDeliveryShortfall(
                        snapshot: snapshot
                    ) ?? confirmedShortfall
                } else {
                    if uncertainSince == nil {
                        uncertainSince = timestamp
                    }
                    if let uncertainSince,
                       elapsed(from: uncertainSince, to: timestamp)
                           >= configuration.recoveryConfirmation {
                        deliveryState = .unknown
                        assistSince = nil
                        shortfallEvidenceSince = nil
                        self.uncertainSince = nil
                        confirmedShortfall = nil
                    }
                }
                return
            }

            let assistIsConfirmed = assistSince.map {
                elapsed(from: $0, to: timestamp)
                    >= configuration.transientAssistGrace
            } ?? false
            let shortfallEvidenceIsConfirmed =
                shortfallEvidenceSince.map {
                    elapsed(from: $0, to: timestamp)
                        >= configuration.shortfallEvidenceConfirmation
                } ?? false

            if assistIsConfirmed && shortfallEvidenceIsConfirmed {
                deliveryState = .sustainedShortfall
                uncertainSince = nil
                confirmedShortfall = ConfirmedPowerDeliveryShortfall(
                    snapshot: snapshot
                )
            } else if assistIsConfirmed {
                deliveryState = .unknown
                uncertainSince = nil
                confirmedShortfall = nil
            } else {
                deliveryState = .transientBatteryAssist
                uncertainSince = nil
                confirmedShortfall = nil
            }
            return
        }

        // A lone idle sample must not restart a pending confirmation. Use
        // the same recovery window as an already confirmed shortfall.
        if deliveryState == .sustainedShortfall || (managedDischargeContext && assistSince != nil) {
            let since = recoverySince ?? timestamp
            recoverySince = since
            if elapsed(from: since, to: timestamp) < configuration.recoveryConfirmation {
                if deliveryState != .sustainedShortfall { deliveryState = .normal }
                return
            }
        }
        assistSince = nil
        shortfallEvidenceSince = nil
        uncertainSince = nil
        recoverySince = nil
        deliveryState = .normal
        confirmedShortfall = nil
    }

    private func isManagedDischargeContext(
        snapshot: TelemetrySnapshot,
        instantaneousState: ManagedChargingState?
    ) -> Bool {
        guard snapshot.adapterMayBeResting, !snapshot.hasClearAdapterCapacityShortfall else { return false }
        return instantaneousState?.isManagedDischarge == true
            || stableManagedState?.isManagedDischarge == true
            || stableManagedState == .optimizedActive
    }

    private mutating func updateManagedState(
        candidate: ManagedChargingState?,
        effectivePolicy: ObservedChargingPolicyStatus?,
        at timestamp: Date
    ) {
        guard identity(for: effectivePolicy) != nil,
              identity(for: effectivePolicy) != .inactive else {
            stableManagedState = nil
            managedCandidate = nil
            return
        }

        settle(
            on: candidate,
            after: confirmationDuration(
                for: candidate,
                previousStableState: stableManagedState
            ),
            at: timestamp
        )
    }

    /// A pause can survive a load spike. A charging sample or a working
    /// adapter contradicts deliberate discharge immediately.
    private mutating func updateReportedState(
        candidate: ManagedChargingState?,
        action: ChargingDecision.State,
        snapshot: TelemetrySnapshot,
        flow: BatteryFlowEvidence,
        at timestamp: Date
    ) {
        var duration: TimeInterval = 0
        var confirmingCharge = false
        if case let .chargedToFull(reason, _) = stableManagedState,
           action.fullChargeReason == reason, snapshot.batteryLevel == 100, flow == .discharging {
            // Stabilize the reason only. The delivery tracker still sees each
            // sample and can confirm a real shortfall on its usual schedule.
            duration = configuration.transientAssistGrace
        } else if case let .reported(previous, _) = stableManagedState, previous == action,
                  !snapshot.belowReportedDischargeTarget, candidate?.explainsChargingDecision != true {
            switch (action.phase, flow) {
            case (.paused, .charging):
                duration = configuration.recoveryConfirmation
                confirmingCharge = true
            case (.paused, _), (.discharging, .calm):
                duration = configuration.transientAssistGrace
            default:
                break
            }
        }
        settle(on: candidate, after: duration, confirmingCharge: confirmingCharge, at: timestamp)
    }

    private mutating func settle(
        on candidate: ManagedChargingState?,
        after requiredDuration: TimeInterval,
        confirmingCharge: Bool = false,
        at timestamp: Date
    ) {
        if candidate == stableManagedState {
            managedCandidate = nil
            return
        }

        // Both assistance and charging can resolve to the same neutral state
        // (including nil). Only consecutive charging time ends a pause early.
        if managedCandidate?.state != candidate || managedCandidate?.confirmingCharge != confirmingCharge {
            managedCandidate = ManagedCandidate(state: candidate, confirmingCharge: confirmingCharge, since: timestamp)
        }
        guard let pending = managedCandidate,
              elapsed(from: pending.since, to: timestamp) >= requiredDuration else { return }

        stableManagedState = candidate
        managedCandidate = nil
    }

    private func confirmationDuration(
        for candidate: ManagedChargingState?,
        previousStableState: ManagedChargingState?
    ) -> TimeInterval {
        let whileHolding = previousStableState?.isHolding == true
        let whileReducing = previousStableState?.isManagedDischarge == true
        let whileAboveSelectedLimit =
            previousStableState?.isAboveSelectedLimit == true
        let whileChargingBeyondLimit: Bool
        if case .chargingBeyondLimit = previousStableState {
            whileChargingBeyondLimit = true
        } else {
            whileChargingBeyondLimit = false
        }

        switch candidate {
        case .reported, .chargedToFull:
            return 0
        case .holdingAtLimit, .optimizedHold:
            return configuration.holdConfirmation
        case .reducingToLimit, .optimizedDischarging:
            return configuration.reductionConfirmation
        case .chargingBeyondLimit:
            return whileHolding || whileReducing
                || whileAboveSelectedLimit
                ? configuration.recoveryConfirmation
                : 0
        case .aboveConfiguredLimit:
            if whileChargingBeyondLimit {
                return configuration.recoveryConfirmation
            }
            return whileHolding || whileReducing
                ? configuration.transientAssistGrace
                : 0
        case .chargingToLimit, .optimizedCharging:
            return whileHolding || whileReducing
                ? configuration.recoveryConfirmation
                : 0
        case .limitConfigured, .optimizedActive, nil:
            if whileAboveSelectedLimit {
                return configuration.recoveryConfirmation
            }
            return whileHolding || whileReducing
                ? configuration.transientAssistGrace
                : 0
        }
    }

    private func fallbackManagedState(
        for policy: ObservedChargingPolicyStatus?
    ) -> ManagedChargingState? {
        switch policy {
        case let .manualLimit(targetPercent, _):
            guard (1...100).contains(targetPercent) else {
                return nil
            }
            return .limitConfigured(targetPercent: targetPercent)
        case .optimizedCharging:
            return .optimizedActive
        case .inactive, .unavailable, nil:
            return nil
        }
    }

    private mutating func resolveExternalPowerState(
        snapshot: TelemetrySnapshot,
        flow: BatteryFlowEvidence,
        at timestamp: Date
    ) -> ExternalPowerState {
        if stableManagedState?.isHolding == true,
           deliveryState != .sustainedShortfall {
            return .holding
        }

        if flow == .charging {
            physicalHoldSince = nil
            return .charging
        }

        // Even a light discharge can fit inside the physical hold tolerance.
        guard stableManagedState?.isManagedDischarge != true,
              !snapshot.isRunningFromBatteryWithIdleAdapter,
              snapshot.isHoldingBatteryLevelCandidate else {
            physicalHoldSince = nil
            return .connected
        }

        if physicalHoldSince == nil {
            physicalHoldSince = timestamp
        }
        guard let physicalHoldSince,
              elapsed(from: physicalHoldSince, to: timestamp)
                >= configuration.holdConfirmation else {
            return .connected
        }
        return .holding
    }

    private mutating func resetTemporalEvidence() {
        lastDecision = nil
        decisionMissingSince = nil
        stableManagedState = nil
        managedCandidate = nil
        physicalHoldSince = nil
        assistSince = nil
        shortfallEvidenceSince = nil
        recoverySince = nil
        uncertainSince = nil
        deliveryState = .normal
        confirmedShortfall = nil
        unavailableSince = nil
        optimizedChargingUnknownSince = nil
        lastAvailablePolicy = nil
    }

    private func elapsed(from start: Date, to end: Date) -> TimeInterval {
        max(end.timeIntervalSince(start), 0)
    }
}
