import Foundation

struct DisplayedPowerMeasurement: Equatable, Sendable {
    /// Keep the balanced route weight separate from an outward-rounded
    /// limit. A limit need not equal the nearest tenth used for the ribbon.
    enum Bound: Equatable, Sendable {
        case atMost(Double)
        case atLeast(Double)

        var formatted: String {
            switch self {
            case .atMost(let value): "≤\u{2009}" + Formatters.power(value)
            case .atLeast(let value): "≥\u{2009}" + Formatters.power(value)
            }
        }

        var spoken: String {
            switch self {
            case .atMost(let value): L10n.tr("flow.value.atMost", Formatters.power(value))
            case .atLeast(let value): L10n.tr("flow.value.atLeast", Formatters.power(value))
            }
        }
    }

    let watts: Double
    let isApproximate: Bool
    var bound: Bound?

    var formatted: String {
        bound?.formatted ?? Formatters.power(watts)
    }

    var spoken: String { bound?.spoken ?? formatted }
}

extension TelemetrySnapshot {
    var statusHeadline: String {
        statusHeadline(resolvedState: nil)
    }

    func statusHeadline(resolvedState: ResolvedPowerState?) -> String {
        if !externalConnected {
            return L10n.text("status.runningOnBattery")
        }

        if resolvedState?.powerDeliveryState == .sustainedShortfall {
            return L10n.text("status.adapterBatteryAssist")
        }

        let managedState: ManagedChargingState?
        if let resolvedState {
            managedState = resolvedState.managedChargingState
        } else {
            managedState = managedChargingState
        }
        if let managedHeadline = managedChargingHeadline(for: managedState) {
            return managedHeadline
        }

        let resolvedExternalPowerState = resolvedState?.externalPowerState
            ?? externalPowerState
        switch resolvedExternalPowerState {
        case .onBattery:
            return L10n.text("status.runningOnBattery")
        case .charging:
            return L10n.text("status.chargingFromExternalPower")
        case .holding:
            return L10n.text("status.holdingCurrentLevel")
        case .connected:
            break
        }

        // Production UI supplies a temporally resolved state. Do not bypass
        // its grace periods with one raw input/load sample.
        if resolvedState != nil {
            return L10n.text("status.externalPowerConnected")
        }

        if let deficit = estimatedPowerDeficitW, deficit > 5 {
            return L10n.text("status.adapterBatteryAssist")
        }

        return L10n.text("status.externalPowerConnected")
    }

    var statusSubheadline: String {
        statusSubheadline(resolvedState: nil)
    }

    func statusSubheadline(resolvedState: ResolvedPowerState?) -> String {
        if !externalConnected {
            return L10n.text("status.subheadline.batteryOnly")
        }

        if let resolvedState,
           resolvedState.powerDeliveryState == .sustainedShortfall {
            return stablePowerDeliverySubheadline(
                confirmedShortfall: resolvedState.confirmedShortfall
            )
        }

        let managedState: ManagedChargingState?
        if let resolvedState {
            managedState = resolvedState.managedChargingState
        } else {
            managedState = managedChargingState
        }
        if resolvedState?.powerDeliveryState == .transientBatteryAssist {
            switch managedState {
            case .holdingAtLimit, .reported(.manualLimit(.paused), _),
                 .reported(.optimizedLimit(.paused), _):
                return L10n.text(
                    "status.subheadline.manualLimit.transientAssist"
                )
            case .optimizedHold, .reported(.optimized(.paused), _):
                return L10n.text(
                    "status.subheadline.optimizedCharging.transientAssist"
                )
            case .chargingToLimit, .chargingBeyondLimit,
                 .aboveConfiguredLimit, .reducingToLimit,
                 .limitConfigured, .optimizedCharging, .optimizedActive,
                 .optimizedDischarging, .reported, .chargedToFull, nil:
                break
            }
        }

        if let managedSubheadline = managedChargingSubheadline(
            for: managedState
        ) {
            return managedSubheadline
        }

        let resolvedExternalPowerState = resolvedState?.externalPowerState
            ?? externalPowerState
        if resolvedExternalPowerState == .holding {
            return L10n.text("status.subheadline.holdingCurrentLevel")
        }

        if let resolvedState {
            switch resolvedState.powerDeliveryState {
            case .transientBatteryAssist:
                return L10n.text(
                    "status.subheadline.transientBatteryAssist"
                )
            case .unknown:
                return L10n.text("status.subheadline.qualityUnknown")
            case .normal:
                switch chargerAdequacy {
                case .ample, .adequate:
                    return powerDeliverySubheadline
                case .insufficient, .constrained, .disconnected, .unknown:
                    return L10n.text(
                        "status.subheadline.externalPowerConnected"
                    )
                }
            case .sustainedShortfall:
                break
            }
        }

        return powerDeliverySubheadline
    }

    private var powerDeliverySubheadline: String {
        switch chargerAdequacy {
        case .insufficient:
            if let deficit = estimatedPowerDeficitW {
                return L10n.tr(
                    "status.subheadline.deficit",
                    Formatters.power(deficit)
                )
            }
            return L10n.text("status.subheadline.powerLimited")
        case .constrained:
            if let adapterInputPowerW, let systemLoadW {
                return L10n.tr(
                    "status.subheadline.inputVsLoad",
                    Formatters.power(adapterInputPowerW),
                    Formatters.power(systemLoadW)
                )
            }
            return L10n.text("status.subheadline.tightHeadroom")
        case .ample:
            if let headroom = ratedHeadroomW {
                return L10n.tr(
                    "status.subheadline.ratedHeadroom",
                    Formatters.ratedPower(headroom)
                )
            }
            return L10n.text("status.subheadline.currentChargerHealthy")
        case .adequate:
            return L10n.text("status.subheadline.currentChargerSufficient")
        case .disconnected:
            return L10n.text("status.subheadline.batteryOnly")
        case .unknown:
            return L10n.text("status.subheadline.qualityUnknown")
        }
    }

    private func stablePowerDeliverySubheadline(
        confirmedShortfall: ConfirmedPowerDeliveryShortfall?
    ) -> String {
        guard let confirmedShortfall else {
            return powerDeliverySubheadline
        }

        return L10n.tr(
            "status.subheadline.inputVsLoad",
            Formatters.power(confirmedShortfall.adapterInputPowerW),
            Formatters.power(confirmedShortfall.systemLoadW)
        )
    }

    var managedChargingHeadline: String? {
        managedChargingHeadline(for: managedChargingState)
    }

    func managedChargingHeadline(
        for managedChargingState: ManagedChargingState?
    ) -> String? {
        guard let managedChargingState else {
            return nil
        }

        switch managedChargingState {
        case let .reported(state, _):
            return state.headline(level: batteryLevel)
        case let .chargedToFull(reason, _):
            return reason.headline
        case let .chargingToLimit(targetPercent):
            return L10n.tr(
                "status.manualLimit.charging",
                Formatters.percent(Double(targetPercent))
            )
        case let .chargingBeyondLimit(targetPercent):
            return L10n.tr(
                "status.manualLimit.chargingBeyond",
                Formatters.percent(Double(targetPercent))
            )
        case let .aboveConfiguredLimit(targetPercent):
            return L10n.tr(
                "status.manualLimit.above",
                Formatters.percent(Double(targetPercent))
            )
        case let .reducingToLimit(targetPercent):
            return L10n.tr(
                "status.manualLimit.reducing",
                Formatters.percent(Double(targetPercent))
            )
        case let .holdingAtLimit(targetPercent):
            return L10n.tr(
                "status.manualLimit.holding",
                Formatters.percent(Double(targetPercent))
            )
        case .optimizedCharging:
            return L10n.text("status.optimizedCharging.active")
        case .optimizedHold:
            return L10n.text("status.optimizedCharging.holding")
        case .optimizedActive:
            return L10n.text("status.optimizedCharging.active")
        case .optimizedDischarging:
            return L10n.text("status.optimizedCharging.discharging")
        case .limitConfigured:
            return nil
        }
    }

    var managedChargingSubheadline: String? {
        managedChargingSubheadline(for: managedChargingState)
    }

    func managedChargingSubheadline(
        for managedChargingState: ManagedChargingState?
    ) -> String? {
        guard let managedChargingState else {
            return nil
        }

        switch managedChargingState {
        case let .reported(state, target):
            return state.detail(snapshot: self, target: target)
        case let .chargedToFull(reason, target):
            return reason.detail(target: target)
        case .chargingToLimit:
            return L10n.text("status.subheadline.manualLimit.charging")
        case .chargingBeyondLimit:
            return L10n.text(
                "status.subheadline.manualLimit.chargingBeyond"
            )
        case .aboveConfiguredLimit:
            return L10n.text("status.subheadline.manualLimit.above")
        case .reducingToLimit:
            return L10n.text("status.subheadline.manualLimit.reducing")
        case .holdingAtLimit:
            return L10n.text("status.subheadline.manualLimit.holding")
        case .optimizedCharging:
            return L10n.text("status.subheadline.optimizedCharging.active")
        case .optimizedHold:
            if estimatedChargeCompletion != nil {
                return ChargingDecision.State.optimized(.paused).detail(
                    snapshot: self, target: chargingPolicyStatus?.targetPercent
                )
            }
            return L10n.text("status.subheadline.optimizedCharging.holding")
        case .optimizedActive:
            return L10n.text(
                "status.subheadline.optimizedCharging.activeFlowUnknown"
            )
        case let .optimizedDischarging(limitPercent):
            guard let limitPercent, estimatedChargeCompletion == nil else {
                return ChargingDecision.State.optimized(.discharging).detail(snapshot: self, target: limitPercent)
            }
            return L10n.tr(
                "status.subheadline.optimizedCharging.discharging",
                Formatters.percent(Double(limitPercent))
            )
        case .limitConfigured:
            return nil
        }
    }

    var managedChargingDiagnosticTitle: String? {
        managedChargingDiagnosticTitle(for: managedChargingState)
    }

    func managedChargingDiagnosticTitle(
        for managedChargingState: ManagedChargingState?
    ) -> String? {
        guard let managedChargingState else {
            return nil
        }

        switch managedChargingState {
        case let .limitConfigured(targetPercent):
            return L10n.tr(
                "status.manualLimit.active",
                Formatters.percent(Double(targetPercent))
            )
        case .optimizedActive:
            return L10n.text("status.optimizedCharging.active")
        case .chargingToLimit, .chargingBeyondLimit,
             .aboveConfiguredLimit, .reducingToLimit, .holdingAtLimit,
             .optimizedCharging, .optimizedHold, .optimizedDischarging, .reported, .chargedToFull:
            return managedChargingHeadline(for: managedChargingState)
        }
    }

    var managedChargingDiagnosticMessage: String? {
        managedChargingDiagnosticMessage(for: managedChargingState)
    }

    func managedChargingDiagnosticMessage(
        for managedChargingState: ManagedChargingState?
    ) -> String? {
        guard let managedChargingState else {
            return nil
        }

        switch managedChargingState {
        case .limitConfigured:
            return L10n.text("status.subheadline.manualLimit.active")
        case .chargingBeyondLimit:
            return L10n.text(
                "diag.manualLimit.chargingBeyond.message"
            )
        case .aboveConfiguredLimit:
            return L10n.text("diag.manualLimit.above.message")
        case .optimizedActive:
            return L10n.text(
                "status.subheadline.optimizedCharging.activeFlowUnknown"
            )
        case .chargingToLimit, .reducingToLimit, .holdingAtLimit,
             .optimizedCharging, .optimizedHold, .optimizedDischarging, .reported, .chargedToFull:
            return managedChargingSubheadline(for: managedChargingState)
        }
    }

    func diagnosticsExcludingPrimaryStatus(
        _ diagnostics: [DiagnosticItem],
        resolvedState: ResolvedPowerState?
    ) -> [DiagnosticItem] {
        guard shouldHideManagedChargingDiagnostic(
            resolvedState: resolvedState
        ) else {
            return diagnostics
        }

        return diagnostics.filter { $0.kind != .managedCharging }
    }

    private func shouldHideManagedChargingDiagnostic(
        resolvedState: ResolvedPowerState?
    ) -> Bool {
        guard externalConnected else { return false }
        if let resolvedState, resolvedState.powerDeliveryState == .sustainedShortfall {
            // A confirmed warning owns the recovery window. A configured
            // limit is still useful, but a competing cause of discharge is not.
            return resolvedState.managedChargingState?.isManagedDischarge == true
        }
        let managedState = resolvedState?.managedChargingState ?? managedChargingState
        return managedChargingHeadline(for: managedState) != nil
    }

    /// The Mac's number from the live diagram, without the sign for a limit.
    var primaryDisplayedPower: DisplayedPowerMeasurement? {
        PowerFlowReadings(snapshot: self).menuBarPower
    }

    var menuBarTitle: String {
        let battery = batteryLevel.map(Formatters.percent) ?? "--"

        if let primaryDisplayedPower {
            return "\(battery) · \(primaryDisplayedPower.formatted)"
        }

        return battery
    }

    var menuBarSymbolName: String {
        if externalPowerState == .connected,
           chargerAdequacy == .insufficient,
           !shouldSuppressPowerDeliveryWarnings {
            return "exclamationmark.triangle.fill"
        }
        return externalPowerState.menuBarSymbolName
    }

    func menuBarSymbolName(
        using diagnostics: [DiagnosticItem],
        externalPowerState: ExternalPowerState? = nil
    ) -> String {
        let resolvedState = externalPowerState ?? self.externalPowerState

        if resolvedState == .connected,
           diagnostics.contains(where: {
               $0.kind == .powerDeliveryShortfall
           }) {
            return "exclamationmark.triangle.fill"
        }

        return resolvedState.menuBarSymbolName
    }
}
