import Foundation

/// The charging policy configuration that PowerLens can observe from macOS.
///
/// PowerLens observes this state only. It never changes or temporarily
/// overrides the user's charging settings. A configured manual limit does not
/// prove that macOS is enforcing it in every sample: macOS can temporarily
/// charge beyond the selected limit.
enum ObservedChargingPolicyStatus: Codable, Equatable, Sendable {
    /// macOS does not currently report a manual limit or optimized charging.
    case inactive

    /// The user-selected manual charge limit is enabled.
    ///
    /// The percentage comes from macOS at runtime. It is intentionally not
    /// restricted to the set of values offered by the current Settings UI.
    /// Physical battery telemetry determines whether charging is currently
    /// following, holding at, or temporarily exceeding this limit.
    ///
    /// macOS can engage Optimized Battery Charging while a limit is set. It
    /// then delays charging below the limit, and can run the Mac from the
    /// battery while the adapter stays connected. `nil` means macOS could not
    /// say whether it is engaged: the limit still applies, but optimized
    /// charging cannot explain anything.
    case manualLimit(targetPercent: Int, optimizedChargingEngaged: Bool? = false)

    /// Optimized Battery Charging is currently engaged.
    case optimizedCharging

    /// The policy could not be inspected safely on this version of macOS.
    case unavailable

    var targetPercent: Int? {
        guard case .manualLimit(let targetPercent, _) = self, (1...100).contains(targetPercent) else {
            return nil
        }
        return targetPercent
    }
}

/// An injectable, read-only boundary for charging-policy telemetry.
protocol ChargingPolicyReading: Sendable {
    func readChargingPolicyObservation(includeDecision: Bool) -> ChargingPolicyObservation
}

extension ChargingPolicyReading {
    func readChargingPolicyObservation() -> ChargingPolicyObservation {
        readChargingPolicyObservation(includeDecision: true)
    }

    /// Convenience for consumers that only need the user-facing policy state.
    func readChargingPolicyStatus() -> ObservedChargingPolicyStatus {
        readChargingPolicyObservation().status
    }
}
