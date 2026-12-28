import Foundation
import Testing
@testable import PowerLens

struct ManagedDischargeTests {
    enum Path: CaseIterable {
        case reportedOBC, reportedLimit, inferredLimit, optimizedActive

        func sample(at seconds: Int, input: Double?, battery: Double, rating: Double? = 97) -> TelemetrySnapshot {
            let action: ChargingDecision.State? = switch self {
            case .reportedOBC: .optimized(.discharging)
            case .reportedLimit: .manualLimit(.discharging)
            case .inferredLimit, .optimizedActive: nil
            }
            let policy: ObservedChargingPolicyStatus = self == .optimizedActive
                ? .optimizedCharging : .manualLimit(targetPercent: 90)
            return makeTelemetrySnapshot(
                timestamp: Date(timeIntervalSince1970: 1_775_000_000 + Double(seconds)),
                batteryLevel: self == .reportedLimit || self == .inferredLimit ? 95 : 82,
                batteryCurrentA: -battery / 12.25, batteryPowerW: battery, batteryPowerSource: .directTelemetry,
                adapterInputPowerW: input, systemLoadW: (input ?? 0) + battery, adapterMaxPowerW: rating
            ).withChargingPolicyStatus(policy, decision: action.map { ChargingDecision(state: $0) })
        }
    }

    enum Load: CaseIterable {
        case nearCapacity, steady, crossingCapacity, crossingBatteryPower, modest, restingOnce, missingRating

        func sample(_ path: Path, tick: Int, cadence: Int) -> TelemetrySnapshot {
            let dip = tick % 5 == 3
            let (input, battery): (Double, Double) = switch self {
            case .nearCapacity: (94, dip ? 4.9 : 6.2)
            case .steady: (50, 20)
            case .crossingCapacity: (tick.isMultiple(of: 2) ? 78.2 : 77.3, 14)
            case .crossingBatteryPower: (20, tick.isMultiple(of: 2) ? 19.8 : 20.2)
            case .modest: (12, 6)
            case .restingOnce: (dip ? 0.1 : 94, 6.2)
            case .missingRating: (94, 6.2)
            }
            return path.sample(at: tick * cadence, input: input, battery: battery,
                               rating: self == .missingRating && dip ? nil : 97)
        }
    }

    @Test(arguments: Path.allCases, Load.allCases)
    func workingSupplyStillWarns(path: Path, load: Load) {
        for cadence in [3, 10] {
            var tracker = PowerStateTracker()
            var first: Int?
            var lostWarning = false
            for tick in 0...(360 / cadence) {
                let state = tracker.resolve(load.sample(path, tick: tick, cadence: cadence))
                if state.powerDeliveryState == .sustainedShortfall {
                    if first == nil { first = tick * cadence }
                } else if first != nil {
                    lostWarning = true
                }
            }
            let expected = cadence == 10 ? 20 : (load == .nearCapacity ? 18 : 15)
            #expect(first == expected, "cadence \(cadence)s")
            #expect(!lostWarning)
        }
    }

    @Test(arguments: Path.allCases, [(0.1 as Double?, 8.0), (0.24, 20), (1.2, 6.2), (2, 8), (nil, 8)])
    func restingOrUnreadableInputDoesNotWarn(path: Path, values: (Double?, Double)) {
        var tracker = PowerStateTracker()
        for t in stride(from: 0, through: 60, by: 3) {
            let state = tracker.resolve(path.sample(at: t, input: values.0, battery: values.1))
            #expect(state.powerDeliveryState != .sustainedShortfall)
        }
    }

    @Test(arguments: Path.allCases)
    func onlyConfirmedManagedDischargeClearsPendingEvidence(path: Path) {
        for recovery in [5, 6] {
            var tracker = PowerStateTracker()
            for t in [0, 6, 9] {
                _ = tracker.resolve(path.sample(at: t, input: 50, battery: 20))
            }
            for t in [10, 10 + recovery] {
                _ = tracker.resolve(path.sample(at: t, input: 0.1, battery: 8))
            }
            let resumed = tracker.resolve(path.sample(at: 18, input: 50, battery: 20))
            #expect(resumed.powerDeliveryState == (recovery == 5 ? .sustainedShortfall : .transientBatteryAssist))
        }
    }

    @Test(arguments: Path.allCases)
    func firstInputAboveTheIdleBoundaryAllowsWarnings(path: Path) {
        var tracker = PowerStateTracker()
        for t in [0, 6, 12] {
            _ = tracker.resolve(path.sample(at: t, input: 2.001, battery: 8))
        }
        let s = path.sample(at: 15, input: 2.001, battery: 8)
        #expect(tracker.resolve(s).powerDeliveryState == .sustainedShortfall)
        #expect(s.diagnostics.contains { $0.kind == .powerDeliveryShortfall })
    }

    @Test(arguments: [ChargingDecision.State.manualLimit(.discharging), .optimizedLimit(.discharging), .optimized(.discharging)])
    func aHigherGoalEndsThePreviousExplanationEvenDuringACalmReading(action: ChargingDecision.State) {
        var tracker = PowerStateTracker()
        for (second, level, watts) in [(0, 91.0, 1.4), (3, 89.0, 0.0), (6, 89.0, 8.0)] {
            let reading = makeTelemetrySnapshot(
                timestamp: Date(timeIntervalSince1970: Double(second)), batteryLevel: level,
                batteryCurrentA: -watts / 12.25, batteryPowerW: watts,
                adapterInputPowerW: 0.1, systemLoadW: 0.1 + watts, adapterMaxPowerW: 97
            ).withChargingPolicyStatus(.manualLimit(targetPercent: 90), decision: .init(state: action, limit: 90))
            let state = tracker.resolve(reading)
            let stillManaged = second == 0 || action == .optimized(.discharging)
            #expect((state.managedChargingState?.isManagedDischarge == true) == stillManaged)
            if second == 6, !stillManaged { #expect(state.powerDeliveryState == .transientBatteryAssist) }
        }
    }

    @Test(arguments: [ChargingDecision.State.manualLimit(.discharging), .optimizedLimit(.discharging), .notEngaged])
    func aHigherGoalCannotExplainDischarge(action: ChargingDecision.State) {
        let inactive = action == .notEngaged
        var tracker = PowerStateTracker()
        for t in [0, 6, 12, 15] {
            let s = makeTelemetrySnapshot(
                timestamp: Date(timeIntervalSince1970: Double(t)), batteryLevel: 70,
                batteryCurrentA: -8 / 12.25, batteryPowerW: 8, adapterInputPowerW: 0.1,
                systemLoadW: 8.1, adapterMaxPowerW: 97
            ).withChargingPolicyStatus(
                inactive ? .inactive : .manualLimit(targetPercent: 90, optimizedChargingEngaged: true),
                decision: inactive ? nil : .init(state: action, limit: 85)
            )
            let state = tracker.resolve(s)
            #expect(state.managedChargingState?.isManagedDischarge != true)
            #expect((state.powerDeliveryState == .sustainedShortfall) == (t == 15))
        }
    }
}
