import Foundation

/// A read-only observation of PowerUI's current *action*. The configured
/// user limit lives in ObservedChargingPolicyStatus, independently of this.
struct ChargingDecision: Codable, Equatable, Sendable {
    enum Phase: Codable, Equatable, Sendable {
        case charging, paused, cloaking, discharging
    }

    enum State: Codable, Equatable, Sendable {
        case undefined, notEngaged, primed, unknown
        case chargingToFull, userOverride, resuming, gauging
        case optimized(Phase)
        case optimizedLimit(Phase)
        case manualLimit(Phase)

        /// Use the name supplied by this OS, never a numeric ordinal from a
        /// different OS. PowerUI spells "Optimzed" without the second i on 27.
        init(systemName: String) {
            switch systemName {
            case "Undefined": self = .undefined
            case "NotEngaged": self = .notEngaged
            case "NotEngagedButPrimedForChargeLimit": self = .primed
            case "ChargingToFull": self = .chargingToFull
            case "ChargingToFullDueToUserOverride": self = .userOverride
            case "ChargingToFullAfterEngagement": self = .resuming
            case "ChargingUpForGauging": self = .gauging
            case "ChargingToOBC": self = .optimized(.charging)
            case "PausedForOBC": self = .optimized(.paused)
            case "CloakingForOBC": self = .optimized(.cloaking)
            case "DischargingToOBC": self = .optimized(.discharging)
            case "ChargingToOptimzedLimit", "ChargingToOptimizedLimit": self = .optimizedLimit(.charging)
            case "PausedForOptimzedLimit", "PausedForOptimizedLimit": self = .optimizedLimit(.paused)
            case "CloakingForOptimzedLimit", "CloakingForOptimizedLimit": self = .optimizedLimit(.cloaking)
            case "DischargingToOptimzedLimit", "DischargingToOptimizedLimit": self = .optimizedLimit(.discharging)
            case "ChargingToMCL": self = .manualLimit(.charging)
            case "PausedForMCL": self = .manualLimit(.paused)
            case "CloakingForMCL": self = .manualLimit(.cloaking)
            case "DischargingToMCL": self = .manualLimit(.discharging)
            default: self = .unknown
            }
        }

        /// An unfamiliar answer is not an explicit "not engaged". Drop any
        /// cached decision and let independent settings and flow evidence speak.
        var isRecognized: Bool { self != .unknown && self != .undefined }

        var phase: Phase? {
            switch self {
            case .undefined, .notEngaged, .primed, .unknown: nil
            case .chargingToFull, .userOverride, .resuming, .gauging: .charging
            case .optimized(let phase), .optimizedLimit(let phase), .manualLimit(let phase): phase
            }
        }

        var isOptimizedDelay: Bool {
            switch self {
            case .optimized(.paused), .optimized(.discharging), .optimized(.cloaking): true
            default: false
            }
        }
    }

    let state: State
    let optimizedLimit: Int?
    let estimatedCompletion: Date?

    init(state: State, limit: UInt? = nil, estimatedCompletion: Date? = nil) {
        self.state = state
        // The UI query may return 100 even while a different manual limit
        // applies. Only an optimized-limit state can describe this field.
        if case .optimizedLimit = state, let limit, (1...99).contains(limit) {
            optimizedLimit = Int(limit)
        } else {
            optimizedLimit = nil
        }
        self.estimatedCompletion = state.isOptimizedDelay ? estimatedCompletion : nil
    }

    func completion(after now: Date) -> Date? {
        guard let estimatedCompletion else { return nil }
        // Ignore expired dates and distant scheduling sentinels.
        let interval = estimatedCompletion.timeIntervalSince(now)
        return interval > 0 && interval <= 7 * 86400 ? estimatedCompletion : nil
    }
}
