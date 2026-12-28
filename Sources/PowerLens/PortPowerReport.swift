import Foundation

enum USBPowerCoverage: String, Codable, Sendable {
    /// `unverified` means that nothing is known to be attached, but the power
    /// report cannot confirm it. The live view then has no device to explain.
    case complete, partial, unverified, scanFailed

    init(scan: USBConnectionScan?, report: PortPowerReport, reportedPorts: Set<Int>) {
        guard let scan else {
            self = .scanFailed
            return
        }
        // A power-only attachment is invisible until its first report, which
        // can take about a minute. Count it even without a registry entry.
        if report.isComplete, !scan.hasUnmappedDevices, scan.ports.keys.allSatisfy(reportedPorts.contains) {
            self = .complete
        } else if scan.ports.isEmpty, !scan.hasUnmappedDevices, !report.samples.contains(where: { $0.watts > 0 }) {
            self = .unverified
        } else {
            self = .partial
        }
    }
}

extension TelemetrySnapshot {
    /// PortPowerReport already disambiguated repeated port numbers. An
    /// unnumbered report could duplicate any of them and stays in Details.
    var knownUSBOutputMW: Int? {
        guard let portPowerOutputs, !portPowerOutputs.isEmpty else { return nil }
        let knownW = portPowerOutputs.lazy.filter { $0.portIndex != nil }.reduce(0) { $0 + $1.watts }
        // A fractional milliwatt cannot justify a higher minimum. Allow one
        // floating-point step for an integer just below its original value.
        let milliwatts = knownW * 1_000
        let rounded = usbPowerCoverage == .partial ? milliwatts.nextUp.rounded(.down) : milliwatts.rounded()
        return Int(exactly: rounded)
    }
}

/// A single PowerOutDetails read. Connection identity and freshness metadata
/// stay here and in the tracker, never in the exported telemetry model.
struct PortPowerReport {
    struct Sample: Equatable {
        let portIndex: Int?
        let watts: Double
        let voltageV: Double?
        let currentA: Double?
        let allocatedW: Double?
        let accumulatorCount: UInt64?

        func output(named name: String?) -> PortPowerOutput {
            PortPowerOutput(
                portIndex: portIndex, watts: watts, voltageV: voltageV,
                currentA: currentA, allocatedW: allocatedW, deviceName: name
            )
        }

        /// The counter can reset. A changed allocation alone is not evidence
        /// that macOS has sampled the new device's actual draw.
        func isSameMeasurement(as previous: Self) -> Bool {
            if let accumulatorCount, let lastCount = previous.accumulatorCount, accumulatorCount != lastCount {
                return false
            }
            return watts == previous.watts
        }
    }

    let samples: [Sample]
    /// Only a complete read can establish that a previous record disappeared.
    let isComplete: Bool

    init(_ value: Any?) {
        guard let entries = value as? [Any] else {
            samples = []
            isComplete = value == nil
            return
        }

        var parsed: [Sample] = []
        var byPort: [Int: Sample] = [:]
        var conflicts: Set<Int> = []
        var complete = true
        for entry in entries {
            guard let fields = entry as? [String: Any], let sample = Self.parse(fields) else {
                complete = false
                continue
            }
            // Preserve unnumbered outputs, but never infer an identity from
            // their order. Count identical duplicates once and omit conflicts.
            if let port = sample.portIndex {
                if let previous = byPort[port] {
                    // Identical duplicates still render once. Neither kind of
                    // duplicate can certify a complete total for history.
                    complete = false
                    if previous != sample { conflicts.insert(port) }
                    continue
                }
                byPort[port] = sample
            } else {
                // Keep the live reading. Without an index it may duplicate
                // another port, so it cannot establish a total or a zero.
                complete = false
            }
            parsed.append(sample)
        }
        samples = parsed.filter { $0.portIndex.map(conflicts.contains) != true }
        isComplete = complete && conflicts.isEmpty
    }

    private static func parse(_ fields: [String: Any]) -> Sample? {
        typealias Key = TelemetrySystemContract.PowerOutDetailsKey
        func number(_ key: Key) -> NSNumber? {
            guard let value = fields[key.rawValue] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else {
                return nil
            }
            return value
        }
        func positiveValue(_ key: Key) -> Double? {
            guard let value = number(key) else { return nil }
            let scaled = value.doubleValue / 1000
            return scaled > 0 ? scaled : nil
        }

        guard let power = number(.watts), power.doubleValue >= 0 else { return nil }
        var port: Int?
        if fields[Key.portIndex.rawValue] != nil {
            guard let index = number(.portIndex), let value = UInt32(exactly: index), value > 0 else {
                return nil
            }
            port = Int(value)
        }
        return Sample(
            portIndex: port,
            watts: power.doubleValue / 1000,
            voltageV: positiveValue(.voltage),
            currentA: positiveValue(.current),
            allocatedW: positiveValue(.allocatedPower),
            accumulatorCount: number(.accumulatorCount).flatMap { UInt64(exactly: $0) }
        )
    }
}
