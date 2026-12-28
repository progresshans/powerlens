import Foundation

extension ChargingDecision.State {
    func headline(level: Double?) -> String? {
        if case .optimized(.paused) = self, let level, (0...100).contains(level) {
            return L10n.tr("decision.paused.level", Formatters.percent(level))
        }
        return switch self {
        case .undefined, .notEngaged, .primed, .unknown: nil
        case .chargingToFull: L10n.text("decision.full")
        case .userOverride: L10n.text("decision.override")
        case .resuming: L10n.text("decision.resumed")
        case .gauging: L10n.text("decision.gauging")
        case .optimized(.paused): L10n.text("status.optimizedCharging.holding")
        case .optimized(.discharging): L10n.text("status.optimizedCharging.discharging")
        case .optimized(.charging): L10n.text("decision.optimized.charging")
        case .manualLimit(.paused), .optimizedLimit(.paused): L10n.text("decision.limit.paused")
        case .manualLimit(.discharging), .optimizedLimit(.discharging): L10n.text("decision.limit.reducing")
        case .manualLimit(.charging), .optimizedLimit(.charging): L10n.text("decision.limit.charging")
        case .manualLimit(.cloaking), .optimizedLimit(.cloaking), .optimized(.cloaking):
            L10n.text("decision.managing")
        }
    }

    private var explanation: String? {
        switch self {
        case .undefined, .notEngaged, .primed, .unknown: nil
        case .chargingToFull: L10n.text("decision.full.detail")
        case .userOverride: L10n.text("decision.override.detail")
        case .resuming: L10n.text("decision.resumed.detail")
        case .gauging: L10n.text("decision.gauging.detail")
        case .optimized: L10n.text("decision.optimized.detail")
        case .optimizedLimit: L10n.text("decision.optimizedLimit.detail")
        case .manualLimit: L10n.text("decision.manual.detail")
        }
    }

    func detail(snapshot: TelemetrySnapshot, target: Int?) -> String? {
        guard let explanation else { return nil }
        var facts: [String] = []
        if let target {
            let key: String
            if case .optimizedLimit = self {
                key = "decision.optimizedLimit.target"
            } else {
                key = "decision.configured.target"
            }
            facts.append(L10n.tr(key, Formatters.percent(Double(target))))
        }
        if isOptimizedDelay, let completion = snapshot.estimatedChargeCompletion {
            let when = Calendar.current.isDate(completion, inSameDayAs: snapshot.timestamp)
                ? completion.formatted(.dateTime.locale(L10n.locale).hour().minute())
                : completion.formatted(.dateTime.locale(L10n.locale).month().day().hour().minute())
            facts.append("\(L10n.text("decision.finish")) \(when)")
        }
        return facts.isEmpty ? explanation : explanation + "\n" + facts.joined(separator: " · ")
    }
}

extension ChargingDecision.FullChargeReason {
    var headline: String {
        switch self {
        case .gauging: L10n.text("decision.gauging.completed")
        case .userOverride: L10n.text("decision.override.completed")
        }
    }

    func detail(target: Int?) -> String {
        switch self {
        case .gauging:
            guard let target, target < 100 else { return L10n.text("decision.gauging.completed.detail") }
            return L10n.tr("decision.gauging.completed.limit", Formatters.percent(Double(target)))
        case .userOverride:
            return L10n.text("decision.override.completed.detail")
        }
    }
}
